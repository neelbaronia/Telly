import Foundation

@MainActor
protocol VieraTransport: AnyObject {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
    func cancel()
}

private final class VieraHTTP: VieraTransport {
    private let session: URLSession

    init(host: String) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        // The shared delegate rejects redirects and authentication challenges.
        session = URLSession(configuration: config, delegate: LocalTVTrust(host: host, pin: nil),
                             delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in bytes {
            guard data.count < 131072 else {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return (data, response)
    }

    func cancel() { session.invalidateAndCancel() }
    deinit { session.invalidateAndCancel() }
}

/// Read only direct children in UPnP descriptions and SOAP responses.
private final class VieraXML: NSObject, XMLParserDelegate {
    final class Element {
        let name: String
        let namespace: String?
        var children: [Element] = []
        var text = ""

        init(_ name: String, _ namespace: String?) {
            self.name = name
            self.namespace = namespace
        }

        func one(_ name: String) -> Element? {
            let matches = children.filter { $0.name == name }
            guard matches.count == 1, matches[0].namespace == namespace else { return nil }
            return matches[0]
        }

        func value(_ name: String) -> String? {
            guard let child = one(name), child.children.isEmpty else { return nil }
            return child.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var root: Element?
    private var stack: [Element] = []

    static func read(_ data: Data) -> Element? {
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("\0"),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { return nil }
        let parser = XMLParser(data: data)
        let reader = VieraXML()
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil, reader.stack.isEmpty else { return nil }
        return reader.root
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        guard stack.count < 24 else { parser.abortParsing(); return }
        let node = Element(name, namespaceURI)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        stack.last?.text.append(String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        _ = stack.popLast()
    }
}

/// Legacy VIERA TVs with TV Remote enabled. No PIN or encrypted-session support.
@MainActor
final class PanasonicRemote {
    private enum Failure: LocalizedError {
        case unavailable, protectedTV, changed, declined

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Turn on the Panasonic VIERA and enable TV Remote in Network settings."
            case .protectedTV: return "This VIERA requires protected pairing. Telly supports older VIERA TVs without a PIN."
            case .changed: return "The VIERA TV has changed. Check its address and connect again."

            case .declined: return "The VIERA TV declined the command. Check TV Remote settings."
            }
        }
    }

    private enum Endpoint: String {
        case device = "/nrc/ddd.xml"
        case actions = "/nrc/sdd_0.xml"
        case control = "/nrc/control_0"
    }
    private static let control = "urn:panasonic-com:service:p00NetworkControl:1"
    private static let soap = "http://schemas.xmlsoap.org/soap/envelope/"
    private static let keys = [
        "Power": "POWER", "Home": "HOME", "Input": "CHG_INPUT", "Return": "RETURN",
        "Up": "UP", "Down": "DOWN", "Left": "LEFT", "Right": "RIGHT", "Confirm": "ENTER",
        "VolumeUp": "VOLUP", "VolumeDown": "VOLDOWN", "Mute": "MUTE",
        "ChannelUp": "CH_UP", "ChannelDown": "CH_DOWN", "Display": "INFO",
        "Rewind": "REW", "Forward": "FF", "Play": "PLAY", "Pause": "PAUSE",
        "Guide": "EPG", "Menu": "MENU", "Subtitle": "STTL", "Exit": "CANCEL",
        "Num0": "D0", "Num1": "D1", "Num2": "D2", "Num3": "D3", "Num4": "D4",
        "Num5": "D5", "Num6": "D6", "Num7": "D7", "Num8": "D8", "Num9": "D9"
    ]

    private let makeTransport: @MainActor (String) -> any VieraTransport
    private var connection: (any VieraTransport)?
    private var connectedHost: String?

    init(makeTransport: @escaping @MainActor (String) -> any VieraTransport = { VieraHTTP(host: $0) }) {
        self.makeTransport = makeTransport
    }

    func stop() {
        connectedHost = nil
        connection?.cancel()
        connection = nil
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        stop()
        guard TVAddress.isPrivateIPv4(host) else { throw Failure.unavailable }
        if let saved {
            guard saved["host"] == host, let udn = saved["udn"], UUID(uuidString: udn) != nil
            else { throw Failure.changed }
        }
        let http = makeTransport(host)
        connection = http
        do {
            let root = try await request(.device, host: host, http: http)
            let identity = try Self.identity(root)
            if let saved, saved["udn"] != identity.udn { throw Failure.changed }
            let service = try await request(.actions, host: host, http: http)
            try Self.checkActions(service)
            connectedHost = host
            return ["host": host, "udn": identity.udn, "model": identity.model]
        } catch {
            if connection === http { stop() }
            throw error
        }
    }

    private static func identity(_ root: VieraXML.Element) throws -> (udn: String, model: String) {
        guard root.name == "root", root.namespace == "urn:schemas-upnp-org:device-1-0",
              let device = root.one("device"),
              device.value("deviceType") == "urn:panasonic-com:device:p00RemoteController:1",
              device.value("manufacturer")?.lowercased() == "panasonic",
              let udn = device.value("UDN"), udn.hasPrefix("uuid:"),
              let id = UUID(uuidString: String(udn.dropFirst(5))),
              let services = device.one("serviceList"),
              services.children.contains(where: {
                  $0.name == "service" && $0.namespace == root.namespace &&
                  $0.value("serviceType") == control && $0.value("controlURL") == Endpoint.control.rawValue &&
                  $0.value("SCPDURL") == Endpoint.actions.rawValue
              }) else { throw Failure.unavailable }
        let model = device.value("modelNumber") ?? ""
        let display = (1...50).contains(model.utf8.count) && model.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
        }
        return (id.uuidString, display ? "Panasonic " + model : "Panasonic VIERA")
    }

    private static func checkActions(_ service: VieraXML.Element) throws {
        guard service.name == "scpd", service.namespace == "urn:schemas-upnp-org:service-1-0",
              let actions = service.one("actionList") else { throw Failure.unavailable }
        var supportsKey = false
        for action in actions.children {
            guard action.name == "action", action.namespace == service.namespace,
                  let name = action.value("name"), !name.isEmpty else { throw Failure.unavailable }
            // A protected TV may also advertise X_SendKey. Check the whole list first.
            let lower = name.lowercased()
            if ["encrypt", "pincode", "auth", "pair"].contains(where: lower.contains) {
                throw Failure.protectedTV
            }
            if name == "X_SendKey" {
                guard !supportsKey, let argument = action.one("argumentList")?.one("argument"),
                      argument.value("name") == "X_KeyEvent", argument.value("direction") == "in"
                else { throw Failure.unavailable }
                supportsKey = true
            }
        }
        guard supportsKey else { throw Failure.unavailable }
    }

    func press(_ key: String) async throws {
        guard let command = Self.keys[key] else { throw TVCommandError.unsupported }
        guard let host = connectedHost, let http = connection else { throw Failure.unavailable }
        do {
            let reply = try await request(.control, host: host, http: http, command: command)
            guard reply.name == "Envelope", reply.namespace == Self.soap,
                  let body = reply.one("Body"), body.children.count == 1,
                  let response = body.children.first, response.name == "X_SendKeyResponse",
                  response.namespace == Self.control, response.children.isEmpty else { throw Failure.declined }
        } catch {
            if connection === http { stop() }
            throw error
        }
    }

    private func request(_ endpoint: Endpoint, host: String, http: any VieraTransport,
                         command: String? = nil) async throws -> VieraXML.Element {
        try Task.checkCancellation()
        guard let url = URL(string: "http://\(host):55000\(endpoint.rawValue)") else { throw Failure.unavailable }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("text/xml", forHTTPHeaderField: "Accept")
        if let command {
            request.httpMethod = "POST"
            request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
            request.setValue("\"\(Self.control)#X_SendKey\"", forHTTPHeaderField: "SOAPAction")
            let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="\(Self.soap)" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
              <s:Body><u:X_SendKey xmlns:u="\(Self.control)">
                <X_KeyEvent>NRC_\(command)-ONOFF</X_KeyEvent>
              </u:X_SendKey></s:Body>
            </s:Envelope>
            """
            request.httpBody = Data(xml.utf8)
        }
        let (data, response) = try await http.send(request)
        try Task.checkCancellation()
        guard connection === http else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.url == url, response.statusCode == 200,
              let xml = VieraXML.read(data) else { throw endpoint == .control ? Failure.declined : Failure.unavailable }
        return xml
    }
}
