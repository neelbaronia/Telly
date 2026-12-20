import Foundation

@MainActor
protocol VizioTransport: AnyObject {
    var fingerprint: String? { get }
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
    func cancel()
}

private final class VizioHTTPS: VizioTransport {
    private let trust: LocalTVTrust
    private let session: URLSession
    var fingerprint: String? { trust.fingerprint }

    init(host: String, pin: String?) {
        trust = LocalTVTrust(host: host, pin: pin)
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        session = URLSession(configuration: config, delegate: trust, delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65536 else {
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

/// SmartCast uses a TV-displayed PIN followed by a device-specific AUTH header.
@MainActor
final class VizioRemote {
    private enum Failure: LocalizedError {
        case pairAgain, checkCode, busy, unexpected, rejected

        var errorDescription: String? {
            switch self {
            case .pairAgain: return "Check the VIZIO TV address and pair again."
            case .checkCode: return "Enter the four digits shown on the VIZIO TV."
            case .busy: return "Finish or dismiss the pairing prompt on the TV and try again."
            case .unexpected: return "Unexpected response. Check that this TV supports VIZIO SmartCast."

            case .rejected: return "The VIZIO TV declined the command. Reconnect and try again."
            }
        }
    }

    private enum Port: Int { case current = 7345, legacy = 9000 }
    private enum Endpoint: String {
        case start = "/pairing/start"
        case pair = "/pairing/pair"
        case cancel = "/pairing/cancel"
        case input = "/menu_native/dynamic/tv_settings/devices/current_input"
        case key = "/key_command/"
    }
    private struct Response: Decodable {
        struct Status: Decodable { let RESULT: String }
        struct Pairing: Decodable {
            let PAIRING_REQ_TOKEN: Int?
            let CHALLENGE_TYPE: Int?
            let AUTH_TOKEN: String?
        }
        struct Input: Decodable { let CNAME: String? }
        let STATUS: Status
        let ITEM: Pairing?
        let ITEMS: [Input]?
    }
    private struct Connection {
        let host: String
        let port: Port
        let pin: String?
        let http: any VizioTransport
    }

    // SmartCast codeset and code. Codeset 0 expects ASCII for text entry.
    private static let keys: [String: (Int, Int)] = [
        "Power": (11, 2), "Input": (7, 1), "Home": (4, 15), "Return": (4, 0),
        "Up": (3, 8), "Down": (3, 0), "Left": (3, 1), "Right": (3, 7), "Confirm": (3, 2),
        "VolumeUp": (5, 1), "VolumeDown": (5, 0), "Mute": (5, 4),
        "ChannelUp": (8, 1), "ChannelDown": (8, 0), "Display": (4, 6),
        "Rewind": (2, 1), "Forward": (2, 0), "Play": (2, 3), "Pause": (2, 2),
        "Menu": (4, 8), "Subtitle": (4, 4), "Dot": (0, 46),
        "Num0": (0, 48), "Num1": (0, 49), "Num2": (0, 50), "Num3": (0, 51), "Num4": (0, 52),
        "Num5": (0, 53), "Num6": (0, 54), "Num7": (0, 55), "Num8": (0, 56), "Num9": (0, 57)
    ]

    private let makeTransport: @MainActor (String, String?) -> any VizioTransport
    private var connection: Connection?
    private var challenge: (deviceID: String, requestToken: Int)?
    private var authToken: String?

    init(makeTransport: @escaping @MainActor (String, String?) -> any VizioTransport = {
        VizioHTTPS(host: $0, pin: $1)
    }) {
        self.makeTransport = makeTransport
    }

    func stop() {
        if let link = connection, let challenge {
            // Cancel only the still-pending request from this iPhone. Use the
            // same pinned session and never include the user's PIN.
            Task {
                defer { link.http.cancel() }
                _ = try? await request(.cancel, on: link, body: [
                    "DEVICE_ID": challenge.deviceID, "CHALLENGE_TYPE": 1,
                    "PAIRING_REQ_TOKEN": challenge.requestToken, "RESPONSE_VALUE": "1111"
                ])
            }
        } else {
            connection?.http.cancel()
        }
        connection = nil
        authToken = nil
        challenge = nil
    }

    private func open(host: String, port: Port, pin: String?) throws -> Connection {
        stop()
        guard TVAddress.isPrivateIPv4(host) else { throw Failure.pairAgain }
        if let pin, Data(base64Encoded: pin)?.count != 32 { throw Failure.pairAgain }
        let link = Connection(host: host, port: port, pin: pin, http: makeTransport(host, pin))
        connection = link
        return link
    }

    func begin(host: String) async throws {
        let id = UUID().uuidString
        for port in [Port.current, .legacy] {
            let link = try open(host: host, port: port, pin: nil)
            do {
                let reply = try await request(.start, on: link, body: [
                    "DEVICE_ID": id, "DEVICE_NAME": "Telly iPhone"
                ])
                guard reply.ITEM?.CHALLENGE_TYPE == 1,
                      let token = reply.ITEM?.PAIRING_REQ_TOKEN, token >= 0,
                      let pin = link.http.fingerprint, !pin.isEmpty else { throw Failure.unexpected }
                // Use the certificate from the prompt for every request containing a PIN or token.
                _ = try open(host: host, port: port, pin: pin)
                challenge = (id, token)
                return
            } catch {
                guard connection?.http === link.http else { throw CancellationError() }
                stop()
                // Only probe the older port when the first service was unreachable.
                guard port == .current, link.http.fingerprint == nil,
                      let problem = error as? URLError,
                      [.cannotConnectToHost, .timedOut].contains(problem.code) else { throw error }
            }
        }
    }

    func finish(code: String) async throws -> [String: String] {
        guard let link = connection, let challenge else { throw Failure.pairAgain }
        guard code.utf8.count == 4, code.utf8.allSatisfy({ (48...57).contains($0) })
        else { throw Failure.checkCode }
        self.challenge = nil
        do {
            let response = try await request(.pair, on: link, body: [
                "DEVICE_ID": challenge.deviceID, "CHALLENGE_TYPE": 1,
                "PAIRING_REQ_TOKEN": challenge.requestToken, "RESPONSE_VALUE": code
            ])
            guard let token = response.ITEM?.AUTH_TOKEN else { throw Failure.unexpected }
            return try await verify(link, token: token)
        } catch Failure.checkCode {
            if connection?.http === link.http { self.challenge = challenge }
            throw Failure.checkCode
        } catch {
            if connection?.http === link.http { stop() }
            throw error
        }
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        stop()
        guard let saved, saved["host"] == host, let raw = saved["port"],
              let number = Int(raw), let port = Port(rawValue: number),
              let pin = saved["tlsPin"], !pin.isEmpty, let token = saved["authToken"]
        else { throw Failure.pairAgain }
        let link = try open(host: host, port: port, pin: pin)
        do {
            return try await verify(link, token: token)
        } catch {
            if connection?.http === link.http { stop() }
            throw error
        }
    }

    private func verify(_ link: Connection, token: String) async throws -> [String: String] {
        guard let pin = link.pin, (1...256).contains(token.utf8.count),
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.pairAgain }
        // Some sets expose power state before pairing. Read the authenticated input instead.
        let response = try await request(.input, on: link, token: token)
        guard response.ITEMS?.contains(where: { $0.CNAME == "current_input" }) == true
        else { throw Failure.unexpected }
        authToken = token
        return ["host": link.host, "port": String(link.port.rawValue), "model": "VIZIO SmartCast",
                "tlsPin": pin, "authToken": token]
    }

    func press(_ key: String) async throws {
        guard let (set, code) = Self.keys[key] else { throw TVCommandError.unsupported }
        guard let link = connection, let authToken else { throw Failure.pairAgain }
        do {
            _ = try await request(.key, on: link, token: authToken, body: [
                "KEYLIST": [["CODESET": set, "CODE": code, "ACTION": "KEYPRESS"]]
            ])
        } catch {
            if connection?.http === link.http { stop() }
            throw error
        }
    }

    private func request(_ endpoint: Endpoint, on link: Connection, token: String? = nil,
                         body: [String: Any]? = nil) async throws -> Response {
        try Task.checkCancellation()
        var address = URLComponents()
        address.scheme = "https"
        address.host = link.host
        address.port = link.port.rawValue
        address.path = endpoint.rawValue
        guard let url = address.url, url.host == link.host else { throw Failure.pairAgain }
        var request = URLRequest(url: url)
        request.httpMethod = endpoint == .input ? "GET" : "PUT"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "AUTH") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await link.http.send(request)
        try Task.checkCancellation()
        guard endpoint == .cancel || connection?.http === link.http else { throw CancellationError() }
        if let pin = link.pin, link.http.fingerprint != pin { throw Failure.pairAgain }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.unexpected }
        if http.statusCode == 401 || http.statusCode == 403 { throw Failure.pairAgain }
        guard http.statusCode == 200,
              let reply = try? JSONDecoder().decode(Response.self, from: data)
        else { throw Failure.unexpected }
        // SmartCast reports application errors in STATUS, including on HTTP 200.
        switch reply.STATUS.RESULT {
        case "SUCCESS": return reply
        case "BLOCKED": throw Failure.busy
        case "PAIRING_DENIED", "CHALLENGE_INCORRECT", "VALUE_OUT_OF_RANGE":
            throw endpoint == .pair ? Failure.checkCode : Failure.pairAgain
        default: throw endpoint == .key ? Failure.rejected : Failure.pairAgain
        }
    }
}
