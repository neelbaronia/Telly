import Foundation

private typealias Object = [String: Any]

@MainActor
private final class MockLGSocket: TVSocket {
    var fingerprint: String? = "tv-pin"
    var url: URL?
    var pin: String?
    var sent: [String] = []
    var replies: [String]
    var closed = false
    var failSend = false
    var onRead: (() async -> Void)?

    init(_ replies: String...) { self.replies = replies }

    var lastRequest: Object {
        try! JSONSerialization.jsonObject(with: Data(sent.last!.utf8)) as! Object
    }
    var payload: Object { lastRequest["payload"] as! Object }
    var uri: String? { lastRequest["uri"] as? String }

    func open(url: URL, pin: String?, timeout: TimeInterval) async throws {
        self.url = url
        self.pin = pin
    }

    func send(_ text: String) async throws {
        sent.append(text)
        if failSend { throw URLError(.networkConnectionLost) }
    }

    func read(timeout: TimeInterval) async throws -> String {
        precondition(timeout > 0 && timeout <= 45.1)
        await onRead?()
        guard !replies.isEmpty else { throw URLError(.timedOut) }
        return replies.removeFirst().replacingOccurrences(of: "$id", with: lastRequest["id"] as! String)
    }

    func close() { closed = true }
}

@main @MainActor
struct LGTests {
    static let host = "192.168.1.45"
    static let prompt = #"{"id":"$id","type":"response","payload":{"pairingType":"PROMPT","returnValue":true}}"#
    static let paired = #"{"id":"$id","type":"registered","payload":{"client-key":"test-secret"}}"#
    static let ok = #"{"id":"$id","type":"response","payload":{"returnValue":true}}"#
    static let denial = #"{"id":"$id","type":"error","error":"test-secret"}"#
    static let address = "wss://\(host):3001/resources/a/netinput.pointer.sock"

    static func pointerReply(_ path: String) -> String {
        #"{"id":"$id","type":"response","payload":{"socketPath":"\#(path)","returnValue":true}}"#
    }

    static func expectFailure(line: UInt = #line, _ action: () async throws -> Void) async {
        do {
            try await action()
            fatalError("Expected failure at line \(line)")
        } catch {
            precondition(!error.localizedDescription.contains("test-secret"))
        }
    }

    static func main() async throws {
        let first = MockLGSocket(prompt, paired)
        let pointer = MockLGSocket()
        let resumed = MockLGSocket(#"{"type":"registered","payload":{"client-key":"updated-key"}}"#)
        var sockets = [first, pointer, resumed]
        let remote = LGRemote { sockets.removeFirst() }
        first.onRead = { await expectFailure { try await remote.press("Power") } }
        let saved = try await remote.connect(host: host, saved: nil)
        first.onRead = nil
        precondition(first.url?.absoluteString == "wss://\(host):3001" && first.pin == nil)
        precondition(first.sent.count == 1 && first.replies.isEmpty)
        precondition(first.lastRequest["type"] as? String == "register")
        precondition(first.payload["pairingType"] as? String == "PROMPT" && first.payload["client-key"] == nil)
        let manifest = first.payload["manifest"] as! Object
        precondition(manifest["signed"] == nil && manifest["signatures"] == nil)
        precondition((manifest["permissions"] as! [String]).contains("CONTROL_MOUSE_AND_KEYBOARD"))
        precondition(saved == ["model": "LG webOS TV", "host": host, "clientKey": "test-secret", "tlsPin": "tv-pin"])

        var keys = [
            "Up": "UP", "Down": "DOWN", "Left": "LEFT", "Right": "RIGHT",
            "Confirm": "ENTER", "Home": "HOME", "Menu": "MENU", "Return": "BACK",
            "Subtitle": "CC", "Dot": "DASH", "Display": "INFO", "Exit": "EXIT"
        ]
        for digit in 0...9 { keys["Num\(digit)"] = String(digit) }
        first.replies = [pointerReply(address)]
        for (key, button) in keys {
            try await remote.press(key)
            precondition(pointer.sent.last == "type:button\nname:\(button)\n\n")
        }
        precondition(pointer.url?.absoluteString == address && pointer.pin == "tv-pin")
        precondition(first.uri == "ssap://com.webos.service.networkinput/getPointerInputSocket")
        precondition(first.sent.count == 2 && pointer.sent.count == keys.count)
        await expectFailure { try await remote.press("UP\nname:POWER") }
        precondition(pointer.sent.count == keys.count)

        let commands = [
            "Power": "system/turnOff", "ChannelUp": "tv/channelUp", "ChannelDown": "tv/channelDown",
            "VolumeUp": "audio/volumeUp", "VolumeDown": "audio/volumeDown", "Play": "media.controls/play",
            "Pause": "media.controls/pause", "Rewind": "media.controls/rewind", "Forward": "media.controls/fastForward"
        ]
        for (key, uri) in commands {
            first.replies = [denial.replacingOccurrences(of: "$id", with: "late-reply"), ok]
            try await remote.press(key)
            precondition(first.uri == "ssap://" + uri && first.replies.isEmpty)
        }
        for mute in [true, false] {
            first.replies = [#"{"id":"$id","type":"response","payload":{"mute":\#(mute)}}"#, ok]
            try await remote.press("Mute")
            precondition(first.sent.dropLast().last!.contains("getMute"))
            precondition(first.uri == "ssap://audio/setMute" && first.payload["mute"] as? Bool == !mute)
        }
        for (key, app, fallback) in [("Input", "com.webos.app.inputpicker", "com.webos.app.inputmgr"),
                                     ("Guide", "com.webos.app.tvguide", "com.webos.service.iepg")] {
            first.replies = [ok]
            try await remote.press(key)
            precondition(first.uri == "ssap://system.launcher/launch" && first.payload["id"] as? String == app)
            first.replies = [denial, ok]
            try await remote.press(key)
            precondition(first.payload["id"] as? String == fallback)
        }
        let count = first.sent.count
        await expectFailure { try await remote.press("Input") } // Timeout, no retry.
        precondition(first.sent.count == count + 1)
        pointer.failSend = true
        await expectFailure { try await remote.press("Home") }
        precondition(pointer.closed && pointer.sent.count == keys.count + 1)

        let restored = try await remote.connect(host: host, saved: saved)
        precondition(first.closed && resumed.pin == "tv-pin")
        precondition(resumed.payload["client-key"] as? String == "test-secret" && restored["clientKey"] == "updated-key")
        for invalid in ["ws://\(host):3000/", "wss://\(host):8002/", "wss://192.168.1.66:3001/",
                        "wss://other@\(host):3001/", "wss://\(host):3001/path#fragment"] {
            resumed.replies = [pointerReply(invalid)]
            await expectFailure { try await remote.press("Menu") }
        }
        let wrong = MockLGSocket()
        wrong.fingerprint = "other-pin"
        sockets.append(wrong)
        resumed.replies = [pointerReply(address)]
        await expectFailure { try await remote.press("Home") }
        precondition(wrong.closed && wrong.sent.isEmpty)
        remote.stop()
        precondition(resumed.closed && sockets.isEmpty)
        await expectFailure { try await remote.press("VolumeUp") }

        await expectFailure { _ = try await remote.connect(host: "192.168.1.46", saved: saved) }
        let unchanged = MockLGSocket(#"{"type":"registered","payload":{}}"#)
        sockets.append(unchanged)
        let existing = try await remote.connect(host: host, saved: saved)
        precondition(existing == saved)
        remote.stop()
        var noPin = saved
        noPin["tlsPin"] = nil
        await expectFailure { _ = try await remote.connect(host: host, saved: noPin) }
        let changed = MockLGSocket()
        changed.fingerprint = "changed-pin"
        sockets.append(changed)
        await expectFailure { _ = try await remote.connect(host: host, saved: saved) }
        precondition(changed.closed && changed.sent.isEmpty)

        for reply in [denial, prompt, "bad json", #"{"type":"registered","payload":{}}"#,
                      #"{"type":"registered","payload":{"client-key":"","returnValue":true}}"#,
                      #"{"type":"registered","payload":{"client-key":"test-secret","returnValue":false}}"#] {
            let failed = MockLGSocket(reply)
            sockets.append(failed)
            await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
            await expectFailure { try await remote.press("Mute") }
            precondition(failed.closed && failed.sent.count == 1)
        }
        let delayed = MockLGSocket(paired)
        delayed.onRead = { remote.stop() }
        sockets.append(delayed)
        await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
        precondition(delayed.closed)
        print("LG pairing, reconnect, cancellation, socket checks and \(keys.count + commands.count + 3) button mappings passed.")
    }
}
