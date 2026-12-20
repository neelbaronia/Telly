import Foundation

/// LG webOS second-screen control. Pairing and commands stay on the selected TV.
@MainActor
final class LGRemote {
    private typealias Object = [String: Any]

    private enum Failure: LocalizedError {
        case invalidPairing, declined, timedOut, unexpected, pointer, disconnected, busy

        var errorDescription: String? {
            switch self {
            case .invalidPairing: return "Check the LG TV address and pair again."
            case .declined: return "LG TV declined access. Pair again and allow Telly on the TV."
            case .timedOut: return "LG TV took too long to respond. Check the TV and try again."
            case .unexpected: return "Unexpected response from LG TV. Check that this TV supports webOS remote control."
            case .pointer: return "Couldn’t verify the LG TV’s navigation connection. Reconnect to the TV."
            case .disconnected: return "Turn on the LG TV and reconnect on the same Wi-Fi."

            case .busy: return "Wait for the previous button press to finish."
            }
        }
    }

    private static let commands = [
        "VolumeUp": "audio/volumeUp", "VolumeDown": "audio/volumeDown",
        "ChannelUp": "tv/channelUp", "ChannelDown": "tv/channelDown",
        "Play": "media.controls/play", "Pause": "media.controls/pause",
        "Rewind": "media.controls/rewind", "Forward": "media.controls/fastForward",
        "Power": "system/turnOff"
    ]
    private static let buttons = [
        "Up": "UP", "Down": "DOWN", "Left": "LEFT", "Right": "RIGHT",
        "Confirm": "ENTER", "Return": "BACK", "Home": "HOME", "Menu": "MENU",
        "Subtitle": "CC", "Dot": "DASH", "Exit": "EXIT", "Display": "INFO",
        "Num0": "0", "Num1": "1", "Num2": "2", "Num3": "3", "Num4": "4",
        "Num5": "5", "Num6": "6", "Num7": "7", "Num8": "8", "Num9": "9"
    ]

    private let makeSocket: @MainActor () -> any TVSocket
    private var control: (any TVSocket)?
    private var pointer: (any TVSocket)?
    private var pairedHost: String?
    private var sending = false

    init(makeSocket: @escaping @MainActor () -> any TVSocket = { LocalTVSocket() }) {
        self.makeSocket = makeSocket
    }

    func stop() {
        pairedHost = nil
        sending = false
        pointer?.close()
        pointer = nil
        control?.close()
        control = nil
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        stop()
        let pin = saved?["tlsPin"]
        if let saved {
            guard saved["host"] == host, pin?.isEmpty == false,
                  let key = saved["clientKey"], Self.validKey(key) else { throw Failure.invalidPairing }
        }
        var address = URLComponents()
        address.scheme = "wss"
        address.host = host
        address.port = 3001
        guard let url = address.url else { throw Failure.invalidPairing }

        let socket = makeSocket()
        control = socket
        do {
            try await socket.open(url: url, pin: pin, timeout: 6)
            guard socket === control else { throw CancellationError() }
            guard let fingerprint = socket.fingerprint, !fingerprint.isEmpty,
                  pin == nil || pin == fingerprint else { throw Failure.invalidPairing }

            // Request only the capabilities used by the buttons below.
            let manifest: Object = [
                "manifestVersion": 1,
                "appId": Bundle.main.bundleIdentifier ?? "Telly",
                "localizedAppNames": ["": "Telly iPhone"],
                "permissions": ["CONTROL_AUDIO", "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_TV",
                                "CONTROL_MOUSE_AND_KEYBOARD", "CONTROL_POWER", "LAUNCH"]
            ]
            var pairing: Object = ["manifest": manifest, "forcePairing": false, "pairingType": "PROMPT"]
            pairing["client-key"] = saved?["clientKey"]
            let reply = try await exchange(socket, payload: pairing)
            guard socket === control else { throw CancellationError() }
            let issued = reply["client-key"]
            guard let key = (issued == nil ? saved?["clientKey"] : issued as? String),
                  Self.validKey(key) else { throw Failure.unexpected }
            pairedHost = host
            return ["host": host, "model": "LG webOS TV", "clientKey": key, "tlsPin": fingerprint]
        } catch {
            if socket === control { stop() }
            throw error
        }
    }

    private static func validKey(_ key: String) -> Bool {
        (1...512).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    func press(_ key: String) async throws {
        guard let socket = control, let host = pairedHost else { throw Failure.disconnected }
        guard !sending else { throw Failure.busy }
        sending = true
        defer { if socket === control { sending = false } }

        if let command = Self.commands[key] {
            try await exchange(socket, command)
        } else if let button = Self.buttons[key] {
            try await sendButton(button, to: host, via: socket)
        } else if key == "Mute" {
            let status = try await exchange(socket, "audio/getMute")
            guard let muted = status["mute"] as? Bool else { throw Failure.unexpected }
            try await exchange(socket, "audio/setMute", payload: ["mute": !muted])
        } else if key == "Input" || key == "Guide" {
            let input = key == "Input"
            do {
                try await exchange(socket, "system.launcher/launch",
                                   payload: ["id": input ? "com.webos.app.inputpicker" : "com.webos.app.tvguide"])
            } catch TVCommandError.unsupported {
                // Firmware uses different IDs. Only retry after an explicit rejection.
                try await exchange(socket, "system.launcher/launch",
                                   payload: ["id": input ? "com.webos.app.inputmgr" : "com.webos.service.iepg"])
            }
        } else {
            throw TVCommandError.unsupported
        }
    }

    /// SSAP acknowledges the pairing prompt before the viewer grants access.
    /// Only a registered message completes that exchange.
    @discardableResult
    private func exchange(_ socket: any TVSocket, _ command: String? = nil,
                          payload: Object = [:]) async throws -> Object {
        try Task.checkCancellation()
        guard control === socket else { throw CancellationError() }
        let id = UUID().uuidString
        let registering = command == nil
        var request: Object = ["id": id, "type": registering ? "register" : "request", "payload": payload]
        if let command { request["uri"] = "ssap://" + command }
        let data = try JSONSerialization.data(withJSONObject: request)
        try await socket.send(String(decoding: data, as: UTF8.self))

        let deadline = Date(timeIntervalSinceNow: registering ? 45 : 5)
        for _ in 0..<16 {
            guard socket === control else { throw CancellationError() }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw Failure.timedOut }
            let text = try await socket.read(timeout: remaining)
            try Task.checkCancellation()
            guard socket === control else { throw CancellationError() }
            guard let message = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object,
                  let type = message["type"] as? String else { throw Failure.unexpected }
            // webOS may omit the ID on the final registration event.
            guard message["id"] as? String == id || (registering && message["id"] == nil) else { continue }
            let body = message["payload"] as? Object
            if type == "error" || body?["returnValue"] as? Bool == false {
                if registering { throw Failure.declined }
                throw TVCommandError.unsupported
            }
            guard let body else { throw Failure.unexpected }
            if registering && type == "response" {
                if let mode = body["pairingType"] as? String, mode != "PROMPT" { throw Failure.declined }
                continue
            }
            guard type == (registering ? "registered" : "response") else { throw Failure.unexpected }
            return body
        }
        throw Failure.unexpected
    }

    private func sendButton(_ button: String, to host: String, via socket: any TVSocket) async throws {
        do {
            if pointer == nil {
                let info = try await exchange(socket, "com.webos.service.networkinput/getPointerInputSocket")
                guard control === socket else { throw CancellationError() }
                guard let path = info["socketPath"] as? String,
                      let url = URL(string: path), url.scheme == "wss", url.host == host, url.port == 3001,
                      url.user == nil, url.password == nil, url.fragment == nil,
                      let pin = socket.fingerprint else { throw Failure.pointer }
                let channel = makeSocket()
                pointer = channel
                try await channel.open(url: url, pin: pin, timeout: 6)
                guard channel.fingerprint == pin else { throw Failure.pointer }
            }
            try Task.checkCancellation()
            guard control === socket, let pointer else { throw CancellationError() }
            try await pointer.send("type:button\nname:\(button)\n\n")
            guard control === socket else { throw CancellationError() }
        } catch {
            // Never replay a button after an ambiguous send. Reopen on the next press.
            if control === socket {
                pointer?.close()
                pointer = nil
            }
            throw error
        }
    }
}
