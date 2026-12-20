import Foundation

@MainActor
private final class MockSamsungSocket: TVSocket {
    var fingerprint: String? = "tv-pin"
    var requestedURL: URL?
    var expectedPin: String?
    var inbound: [String]
    var sent: [String] = []
    var closed = false
    var openError: URLError?
    var sendFails = false
    var onRead: (() async -> Void)?

    init(_ events: String...) { inbound = events }

    func open(url: URL, pin: String?, timeout: TimeInterval) async throws {
        requestedURL = url
        expectedPin = pin
        if let openError { throw openError }
    }

    func read(timeout: TimeInterval) async throws -> String {
        precondition(timeout > 0 && timeout <= 45)
        await onRead?()
        guard !inbound.isEmpty else { throw URLError(.timedOut) }
        return inbound.removeFirst()
    }

    func send(_ text: String) async throws {
        sent.append(text)
        if sendFails { throw URLError(.networkConnectionLost) }
    }

    func close() { closed = true }

    var query: [String: String] {
        let url = URLComponents(url: requestedURL!, resolvingAgainstBaseURL: false)!
        return Dictionary(uniqueKeysWithValues: url.queryItems!.map { ($0.name, $0.value!) })
    }
}

@main @MainActor
struct SamsungTests {
    static let host = "192.168.1.54"
    static let accepted = #"{"event":"ms.channel.connect","data":{"id":"me","token":"01234567"}}"#
    static let reconnected = #"{"event":"ms.channel.connect","data":{"id":"me","clients":[{"id":"other","attributes":{"token":"11223344"}}]}}"#

    static func expectError(_ action: () async throws -> Void, line: UInt = #line) async {
        do {
            try await action()
            fatalError("Expected a failure at line \(line)")
        } catch {
            precondition(!error.localizedDescription.contains("01234567"))
        }
    }

    static func main() async throws {
        let first = MockSamsungSocket(#"{"event":"ms.remote.touchDisable"}"#, accepted)
        let next = MockSamsungSocket(reconnected)
        let rotated = MockSamsungSocket(#"{"event":"ms.channel.connect","data":{"token":"76543210"}}"#)
        var sockets = [first, next, rotated]
        let remote = SamsungRemote { sockets.removeFirst() }
        first.onRead = {
            await expectError { try await remote.press("Power") }
        }
        let saved = try await remote.connect(host: host, saved: nil)
        precondition(first.sent.isEmpty && first.expectedPin == nil)
        precondition(first.requestedURL?.scheme == "wss" && first.requestedURL?.host == host)
        precondition(first.requestedURL?.port == 8002)
        precondition(first.requestedURL?.path == "/api/v2/channels/samsung.remote.control")
        precondition(first.query == ["name": Data("Telly iPhone".utf8).base64EncodedString()])
        precondition(saved["host"] == host && saved["model"] == "Samsung TV")
        precondition(saved["tlsPin"] == "tv-pin" && saved["token"] == "01234567")

        var keys = [
            "Power": "POWER", "Home": "HOME", "Input": "SOURCE", "Confirm": "ENTER",
            "Up": "UP", "Down": "DOWN", "Right": "RIGHT", "Left": "LEFT",
            "Return": "RETURN", "Exit": "EXIT", "VolumeUp": "VOLUP", "VolumeDown": "VOLDOWN",
            "Mute": "MUTE", "ChannelUp": "CHUP", "ChannelDown": "CHDOWN", "Display": "INFO",
            "Forward": "FF", "Rewind": "REWIND", "Play": "PLAY", "Pause": "PAUSE",
            "Guide": "GUIDE", "Menu": "MENU", "Subtitle": "CAPTION", "Dot": "MINUS"
        ]
        for digit in 0...9 { keys["Num\(digit)"] = String(digit) }
        for (key, code) in keys {
            try await remote.press(key)
            let json = try JSONSerialization.jsonObject(with: Data(first.sent.last!.utf8)) as! [String: Any]
            precondition(json["method"] as? String == "ms.remote.control")
            precondition(json["params"] as? [String: String] == [
                "Cmd": "Click", "Option": "false", "TypeOfRemote": "SendRemoteKey", "DataOfCmd": "KEY_" + code
            ])
        }
        await expectError { try await remote.press("KEY_FACTORY") }
        precondition(first.sent.count == keys.count)

        let restored = try await remote.connect(host: host, saved: saved)
        precondition(first.closed && next.expectedPin == "tv-pin")
        precondition(next.query["token"] == "01234567" && restored == saved)
        next.sendFails = true
        await expectError { try await remote.press("Mute") }
        precondition(next.closed && next.sent.count == 1)
        let updated = try await remote.connect(host: host, saved: restored)
        precondition(updated["token"] == "76543210" && rotated.sent.isEmpty)
        remote.stop()
        await expectError { try await remote.press("Power") }
        precondition(rotated.closed && rotated.sent.isEmpty && sockets.isEmpty)

        // A saved token is bound to its original host and TLS key.
        await expectError { _ = try await remote.connect(host: "192.168.1.55", saved: saved) }
        var incomplete = saved
        incomplete["tlsPin"] = nil
        await expectError { _ = try await remote.connect(host: host, saved: incomplete) }
        let changed = MockSamsungSocket(accepted)
        changed.fingerprint = "different-pin"
        let mismatch = SamsungRemote { changed }
        await expectError { _ = try await mismatch.connect(host: host, saved: saved) }
        precondition(changed.closed && changed.inbound.count == 1)

        let unavailable = MockSamsungSocket()
        unavailable.openError = URLError(.cannotConnectToHost)
        var attempts = 0
        let secure = SamsungRemote {
            attempts += 1
            return unavailable
        }
        await expectError { _ = try await secure.connect(host: host, saved: nil) }
        precondition(attempts == 1 && unavailable.requestedURL?.scheme == "wss" && unavailable.closed)

        let tokenless = MockSamsungSocket(reconnected)
        let acceptedWithoutToken = SamsungRemote { tokenless }
        let noToken = try await acceptedWithoutToken.connect(host: host, saved: nil)
        precondition(noToken["token"] == nil && noToken["tlsPin"] == "tv-pin")
        acceptedWithoutToken.stop()

        for event in [
            #"{"event":"ms.channel.unauthorized"}"#, #"{"event":"ms.channel.timeOut"}"#,
            #"{"event":"ms.error"}"#, #"{"event":"ms.channel.connect","data":{"token":"&bad"}}"#,
            #"{"event":"ms.channel.connect"}"#, #"{"event":"ms.channel.connect","data":{}}"#,
            #"{"event":"ms.channel.ready"}"#, "bad json"
        ] {
            let denied = MockSamsungSocket(event)
            let blocked = SamsungRemote { denied }
            await expectError { _ = try await blocked.connect(host: host, saved: nil) }
            await expectError { try await blocked.press("Power") }
            precondition(denied.closed && denied.sent.isEmpty)
        }

        let delayed = MockSamsungSocket(accepted)
        let cancelled = SamsungRemote { delayed }
        delayed.onRead = { cancelled.stop() }
        await expectError { _ = try await cancelled.connect(host: host, saved: nil) }
        await expectError { try await cancelled.press("Power") }
        precondition(delayed.closed && delayed.sent.isEmpty)
        print("Samsung pairing, reconnect, cancellation and \(keys.count) button mappings passed.")
    }
}
