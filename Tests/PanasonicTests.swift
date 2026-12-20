import Foundation

@MainActor
private final class MockViera: VieraTransport {
    var requests: [URLRequest] = []
    var replies: [String]
    var cancelled = false
    var statusCode = 200
    var responseURL: URL?
    var onRequest: (() -> Void)?

    init(_ replies: String...) { self.replies = replies }
    func cancel() { cancelled = true }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        precondition(!cancelled && !request.httpShouldHandleCookies)
        precondition(request.url?.host == PanasonicTests.host && request.url?.port == 55000)
        precondition(request.url?.scheme == "http" && request.url?.query == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        requests.append(request)
        onRequest?()
        let response = HTTPURLResponse(url: responseURL ?? request.url!, statusCode: statusCode,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(replies.removeFirst().utf8), response)
    }
}

@main @MainActor
struct PanasonicTests {
    static let host = "192.168.0.51"
    static let udn = "AF469EBA-5288-4278-AB5E-BFB345CFA988"
    static let service = "urn:panasonic-com:service:p00NetworkControl:1"
    static let record = ["host": host, "udn": udn, "model": "Panasonic TX-42AS650E"]
    static let device = """
    <root xmlns="urn:schemas-upnp-org:device-1-0">
      <device>
        <deviceType>urn:panasonic-com:device:p00RemoteController:1</deviceType>
        <manufacturer>Panasonic</manufacturer><modelName>Panasonic VIErA</modelName>
        <modelNumber>TX-42AS650E</modelNumber><UDN>uuid:\(udn.lowercased())</UDN>
        <serviceList>
          <service><serviceType>\(service)</serviceType>
            <SCPDURL>/nrc/sdd_0.xml</SCPDURL><controlURL>/nrc/control_0</controlURL>
          </service>
        </serviceList>
      </device>
    </root>
    """
    static let actions = """
    <scpd xmlns="urn:schemas-upnp-org:service-1-0">
      <actionList>
        <action><name>X_SendKey</name>
          <argumentList><argument><name>X_KeyEvent</name><direction>in</direction></argument></argumentList>
        </action>
        <action><name>X_SendString</name></action>
      </actionList>
    </scpd>
    """
    static let success = """
    <soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/">
      <soap:Body><m:X_SendKeyResponse xmlns:m="\(service)"/></soap:Body>
    </soap:Envelope>
    """

    static func expectFailure(_ action: () async throws -> Void, line: UInt = #line) async {
        do {
            try await action()
            fatalError("Expected a failure at line \(line)")
        } catch {}
    }

    static func main() async throws {
        let first = MockViera(device, actions)
        let next = MockViera(device, actions)
        var transports = [first, next]
        let tv = PanasonicRemote { address in
            precondition(address == host)
            return transports.removeFirst()
        }
        await expectFailure { try await tv.press("Power") }
        let paired = try await tv.connect(host: host, saved: nil)
        let restored = try await tv.connect(host: host, saved: paired)
        precondition(paired == record && restored == record && first.cancelled)
        for transport in [first, next] {
            precondition(transport.requests.map { $0.url!.path } == ["/nrc/ddd.xml", "/nrc/sdd_0.xml"])
            precondition(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
        }
        for key in ["Dot", "NRC_POWER-ONOFF", "Power</X_KeyEvent>"] {
            await expectFailure { try await tv.press(key) }
        }
        precondition(next.requests.count == 2)
        var keys = [
            "Home": "HOME", "Power": "POWER", "Return": "RETURN", "Input": "CHG_INPUT",
            "Up": "UP", "Down": "DOWN", "Left": "LEFT", "Right": "RIGHT", "Confirm": "ENTER",
            "VolumeUp": "VOLUP", "VolumeDown": "VOLDOWN", "Mute": "MUTE",
            "ChannelUp": "CH_UP", "ChannelDown": "CH_DOWN", "Display": "INFO", "Exit": "CANCEL",
            "Rewind": "REW", "Forward": "FF", "Play": "PLAY", "Pause": "PAUSE",
            "Menu": "MENU", "Guide": "EPG", "Subtitle": "STTL"
        ]
        for digit in 0...9 { keys["Num\(digit)"] = "D\(digit)" }
        for (name, code) in keys {
            next.replies.append(success)
            try await tv.press(name)
            let request = next.requests.last!
            precondition(request.httpMethod == "POST" && request.url?.path == "/nrc/control_0")
            precondition(request.value(forHTTPHeaderField: "SOAPAction") == "\"\(service)#X_SendKey\"")
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            precondition(body.contains("<X_KeyEvent>NRC_\(code)-ONOFF</X_KeyEvent>"))
        }
        tv.stop()
        precondition(next.cancelled && next.requests.count == keys.count + 2)
        await expectFailure { try await tv.press("Mute") }
        await checkIdentity()
        await checkService()
        try await checkReplies()
        print("Panasonic VIERA identity, capabilities, cancellation and \(keys.count) button mappings passed.")
    }

    private static func checkIdentity() async {
        let forbidden = PanasonicRemote { _ in fatalError("Unexpected connection") }
        for address in ["127.0.0.1", "8.8.8.8", "10.1.2.3:55000", "tv.local"] {
            await expectFailure { _ = try await forbidden.connect(host: address, saved: nil) }
        }
        await expectFailure { _ = try await forbidden.connect(host: "192.168.0.52", saved: record) }
        await expectFailure { _ = try await forbidden.connect(host: host, saved: ["host": host]) }
        let redirect = MockViera(device)
        redirect.statusCode = 307
        let otherURL = MockViera(device)
        otherURL.responseURL = URL(string: "http://192.168.0.52:55000/nrc/ddd.xml")
        let cancelled = MockViera(device)
        for http in [
            redirect, otherURL, cancelled, MockViera("not XML"),
            MockViera("<!DOCTYPE root>" + device),
            MockViera(device.replacingOccurrences(of: "Panasonic", with: "Other")),
            MockViera(device.replacingOccurrences(of: "p00RemoteController", with: "MediaRenderer")),
            MockViera(device.replacingOccurrences(of: udn.lowercased(), with: UUID().uuidString)),
            MockViera(device.replacingOccurrences(of: "/nrc/control_0", with: "/other")),
            MockViera(device.replacingOccurrences(of: "/nrc/sdd_0.xml", with: "http://192.168.0.52/"))
        ] {
            let tv = PanasonicRemote { _ in http }
            if http === cancelled { http.onRequest = { tv.stop() } }
            await expectFailure { _ = try await tv.connect(host: host, saved: record) }
            await expectFailure { try await tv.press("Power") }
            precondition(http.cancelled && http.requests.count == 1)
        }
    }

    private static func checkService() async {
        var invalid = [
            actions.replacingOccurrences(of: "X_SendKey", with: "X_GetStatus"),
            actions.replacingOccurrences(of: "X_KeyEvent", with: "Other"),
            actions.replacingOccurrences(of: ">in<", with: ">out<"),
            String(actions.dropLast(8))
        ]
        for protected in ["X_GetEncryptSessionId", "X_EncryptedCommand", "X_RequestAuth", "X_DisplayPinCode"] {
            invalid.append(actions.replacingOccurrences(of: "X_SendString", with: protected))
        }
        for service in invalid {
            let http = MockViera(device, service)
            let tv = PanasonicRemote { _ in http }
            await expectFailure { _ = try await tv.connect(host: host, saved: nil) }
            await expectFailure { try await tv.press("Power") }
            precondition(http.cancelled && http.requests.count == 2)
            precondition(http.requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    private static func checkReplies() async throws {
        let denied = MockViera(device, actions, success)
        for http in [
            denied, MockViera(device, actions, "<html/>"),
            MockViera(device, actions, success.replacingOccurrences(of: "X_SendKeyResponse", with: "Fault")),
            MockViera(device, actions, success.replacingOccurrences(of: service, with: "urn:unrelated"))
        ] {
            let tv = PanasonicRemote { _ in http }
            _ = try await tv.connect(host: host, saved: nil)
            if http === denied { http.statusCode = 403 }
            await expectFailure { try await tv.press("Power") }
            await expectFailure { try await tv.press("Power") }
            precondition(http.requests.count == 3 && http.cancelled)
        }
    }
}
