import Foundation

/// Local Tizen v2 remote. Only a successful channel handshake authorizes key presses.
@MainActor
final class SamsungRemote {
    private enum Failure: LocalizedError {
        case invalidPairing, declined, timedOut, unexpected, disconnected, busy

        var errorDescription: String? {
            switch self {
            case .invalidPairing: return "Check the Samsung TV address and pair again."
            case .declined: return "Samsung TV declined access. Allow Telly in the TV’s device list and pair again."
            case .timedOut: return "Try pairing again and select Allow on the Samsung TV."
            case .unexpected: return "Unexpected response. Check that this Samsung TV supports local remote control."
            case .disconnected: return "Turn on the Samsung TV and reconnect on the same Wi-Fi."

            case .busy: return "Wait for the previous button press to finish."
            }
        }
    }

    private static let keys = [
        "Power": "KEY_POWER", "Input": "KEY_SOURCE", "Home": "KEY_HOME",
        "Return": "KEY_RETURN", "Exit": "KEY_EXIT", "Confirm": "KEY_ENTER",
        "Up": "KEY_UP", "Down": "KEY_DOWN", "Left": "KEY_LEFT", "Right": "KEY_RIGHT",
        "VolumeUp": "KEY_VOLUP", "VolumeDown": "KEY_VOLDOWN", "Mute": "KEY_MUTE",
        "ChannelUp": "KEY_CHUP", "ChannelDown": "KEY_CHDOWN", "Display": "KEY_INFO",
        "Rewind": "KEY_REWIND", "Forward": "KEY_FF", "Play": "KEY_PLAY", "Pause": "KEY_PAUSE",
        "Menu": "KEY_MENU", "Guide": "KEY_GUIDE", "Subtitle": "KEY_CAPTION", "Dot": "KEY_MINUS",
        "Num0": "KEY_0", "Num1": "KEY_1", "Num2": "KEY_2", "Num3": "KEY_3", "Num4": "KEY_4",
        "Num5": "KEY_5", "Num6": "KEY_6", "Num7": "KEY_7", "Num8": "KEY_8", "Num9": "KEY_9"
    ]

    private let makeSocket: @MainActor () -> any TVSocket
    private var socket: (any TVSocket)?
    private var ready = false
    private var sending = false

    init(makeSocket: @escaping @MainActor () -> any TVSocket = { LocalTVSocket() }) {
        self.makeSocket = makeSocket
    }

    func stop() {
        ready = false
        sending = false
        socket?.close()
        socket = nil
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        try Task.checkCancellation()
        stop()
        let pin = saved?["tlsPin"]
        let token = saved?["token"]
        if let saved {
            guard saved["host"] == host, saved["port"] == "8002", pin?.isEmpty == false,
                  token.map(Self.validToken) ?? true else { throw Failure.invalidPairing }
        }
        var address = URLComponents()
        address.scheme = "wss"
        address.host = host
        address.port = 8002
        address.path = "/api/v2/channels/samsung.remote.control"
        let name = Data("Telly iPhone".utf8).base64EncodedString()
        address.queryItems = [URLQueryItem(name: "name", value: name)]
        if let token { address.queryItems?.append(URLQueryItem(name: "token", value: token)) }
        guard let url = address.url else { throw Failure.invalidPairing }

        let channel = makeSocket()
        socket = channel
        do {
            try await channel.open(url: url, pin: pin, timeout: 8)
            try Task.checkCancellation()
            guard channel === socket else { throw CancellationError() }
            guard let fingerprint = channel.fingerprint, !fingerprint.isEmpty,
                  pin == nil || pin == fingerprint else { throw Failure.invalidPairing }
            let newToken = try await authorize(channel)
            try Task.checkCancellation()
            guard channel === socket else { throw CancellationError() }
            ready = true
            var session = ["host": host, "model": "Samsung TV", "port": "8002", "tlsPin": fingerprint]
            session["token"] = newToken ?? token
            return session
        } catch {
            if channel === socket { stop() }
            throw error
        }
    }

    private nonisolated static func validToken(_ token: String) -> Bool {
        (1...256).contains(token.utf8.count) && token.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
        }
    }

    private func authorize(_ channel: any TVSocket) async throws -> String? {
        // TV apps may emit notifications before the viewer accepts the prompt.
        let deadline = ContinuousClock.now + .seconds(45)
        for _ in 0..<32 {
            let remaining = ContinuousClock.now.duration(to: deadline) / .seconds(1)
            guard remaining > 0 else { throw Failure.timedOut }
            let text = try await channel.read(timeout: remaining)
            try Task.checkCancellation()
            guard channel === socket else { throw CancellationError() }
            guard let response = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let event = response["event"] as? String else { throw Failure.unexpected }
            switch event {
            case "ms.channel.connect":
                guard let data = response["data"] as? [String: Any] else { throw Failure.unexpected }
                // data.clients can include other remotes. Only use our own issued token.
                guard let value = data["token"] else {
                    guard let id = data["id"] as? String, !id.isEmpty else { throw Failure.unexpected }
                    return nil
                }
                guard let token = value as? String, Self.validToken(token) else { throw Failure.unexpected }
                return token
            case "ms.channel.unauthorized": throw Failure.declined
            case "ms.channel.timeOut", "ms.channel.timeout": throw Failure.timedOut
            case "ms.error", "ms.channel.disconnect": throw Failure.unexpected
            default: continue
            }
        }
        throw Failure.unexpected
    }

    func press(_ key: String) async throws {
        try Task.checkCancellation()
        guard let code = Self.keys[key] else { throw TVCommandError.unsupported }
        guard ready, let channel = socket else { throw Failure.disconnected }
        guard !sending else { throw Failure.busy }
        sending = true
        defer { if channel === socket { sending = false } }
        let click: [String: Any] = [
            "method": "ms.remote.control",
            "params": [
                "Cmd": "Click", "TypeOfRemote": "SendRemoteKey", "Option": "false", "DataOfCmd": code
            ]
        ]
        let payload = try JSONSerialization.data(withJSONObject: click)
        do {
            try await channel.send(String(decoding: payload, as: UTF8.self))
            guard channel === socket else { throw CancellationError() }
        } catch {
            // A failed send has ambiguous delivery. Never replay a toggle.
            if channel === socket { stop() }
            throw error
        }
    }
}
