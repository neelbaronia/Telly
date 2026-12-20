import Foundation

@MainActor
private final class MockVizioHTTP: VizioTransport {
    var fingerprint: String? = VizioTests.pin
    var expectedPin: String?
    var requests: [URLRequest] = []
    var replies: [String]
    var status = 200
    var responseURL: URL?
    var failure: URLError.Code?
    var onSend: (() -> Void)?
    var cancelled = false

    init(_ replies: String...) { self.replies = replies }
    func cancel() { cancelled = true }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        precondition(!cancelled && !request.httpShouldHandleCookies)
        precondition(request.url?.scheme == "https" && request.url?.host == VizioTests.host)
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        requests.append(request)
        onSend?()
        if let failure { throw URLError(failure) }
        let response = HTTPURLResponse(url: responseURL ?? request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(replies.removeFirst().utf8), response)
    }

    func body(at index: Int) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: requests[index].httpBody!) as! [String: Any]
    }
}

@main @MainActor
struct VizioTests {
    static let host = "192.168.0.34"
    static let pin = Data(repeating: 67, count: 32).base64EncodedString()
    static let start = #"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"CHALLENGE_TYPE":1,"PAIRING_REQ_TOKEN":35792}}"#
    static let denied = #"{"STATUS":{"RESULT":"PAIRING_DENIED"}}"#
    static let paired = #"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"AUTH_TOKEN":"test-token"}}"#
    static let input = #"{"STATUS":{"RESULT":"SUCCESS"},"ITEMS":[{"CNAME":"current_input","VALUE":"CAST"}]}"#
    static let success = #"{"STATUS":{"RESULT":"SUCCESS"}}"#
    static let record = ["host": host, "model": "VIZIO SmartCast", "port": "7345",
                         "authToken": "test-token", "tlsPin": pin]

    private static func remote(_ sessions: MockVizioHTTP...) -> VizioRemote {
        var pending = sessions
        return VizioRemote { address, pin in
            precondition(address == host)
            let next = pending.removeFirst()
            next.expectedPin = pin
            return next
        }
    }

    static func expectFailure(_ action: () async throws -> Void, line: UInt = #line) async {
        do {
            try await action()
            fatalError("Expected a failure at line \(line)")
        } catch {
            precondition(!error.localizedDescription.contains("test-token"))
        }
    }

    static func main() async throws {
        let initial = MockVizioHTTP(start)
        let pairing = MockVizioHTTP(denied, paired, input)
        let control = MockVizioHTTP(input)
        let tv = remote(initial, pairing, control)
        await expectFailure { _ = try await tv.finish(code: "0123") }
        try await tv.begin(host: host)
        let first = initial.requests[0]
        precondition(initial.cancelled && initial.expectedPin == nil)
        precondition(first.url?.absoluteString == "https://\(host):7345/pairing/start")
        precondition(first.httpMethod == "PUT" && first.value(forHTTPHeaderField: "AUTH") == nil)
        let info = try initial.body(at: 0)
        let id = info["DEVICE_ID"] as! String
        precondition(!id.isEmpty && info["DEVICE_NAME"] as? String == "Telly iPhone")
        await expectFailure { try await tv.press("Mute") }
        for code in ["123", "123x", "12345", "１２３４"] {
            await expectFailure { _ = try await tv.finish(code: code) }
        }
        precondition(pairing.requests.isEmpty)
        await expectFailure { _ = try await tv.finish(code: "0000") }
        let saved = try await tv.finish(code: "0123")
        precondition(saved == record && pairing.expectedPin == pin)
        precondition(pairing.requests.count == 3 && pairing.requests[1].url?.path == "/pairing/pair")
        let submission = try pairing.body(at: 1)
        precondition(submission["DEVICE_ID"] as? String == id && submission["CHALLENGE_TYPE"] as? Int == 1)
        precondition(submission["PAIRING_REQ_TOKEN"] as? Int == 35792)
        precondition(submission["RESPONSE_VALUE"] as? String == "0123")
        precondition(pairing.requests[1].value(forHTTPHeaderField: "AUTH") == nil)
        precondition(pairing.requests[2].value(forHTTPHeaderField: "AUTH") == "test-token")
        await expectFailure { _ = try await tv.finish(code: "0123") }

        let restored = try await tv.connect(host: host, saved: saved)
        precondition(restored == saved && pairing.cancelled && control.expectedPin == pin)
        let check = control.requests[0]
        precondition(check.httpMethod == "GET" && check.httpBody == nil)
        precondition(check.url?.path == "/menu_native/dynamic/tv_settings/devices/current_input")
        precondition(check.value(forHTTPHeaderField: "AUTH") == "test-token")
        var keys = [
            "Power": (11, 2), "Up": (3, 8), "Down": (3, 0), "Confirm": (3, 2),
            "Left": (3, 1), "Right": (3, 7), "Home": (4, 15), "Return": (4, 0),
            "Input": (7, 1), "VolumeUp": (5, 1), "VolumeDown": (5, 0), "Mute": (5, 4),
            "ChannelUp": (8, 1), "ChannelDown": (8, 0), "Display": (4, 6),
            "Play": (2, 3), "Pause": (2, 2), "Forward": (2, 0), "Rewind": (2, 1),
            "Menu": (4, 8), "Subtitle": (4, 4), "Dot": (0, 46)
        ]
        for digit in 0...9 { keys["Num\(digit)"] = (0, 48 + digit) }
        for (name, expected) in keys {
            control.replies.append(success)
            try await tv.press(name)
            let key = control.requests.last!
            precondition(key.url?.absoluteString == "https://\(host):7345/key_command/")
            precondition(key.httpMethod == "PUT" && key.value(forHTTPHeaderField: "AUTH") == "test-token")
            let json = try control.body(at: control.requests.count - 1)
            let entries = json["KEYLIST"] as! [[String: Any]]
            precondition(entries.count == 1 && entries[0]["ACTION"] as? String == "KEYPRESS")
            precondition(entries[0]["CODESET"] as? Int == expected.0 && entries[0]["CODE"] as? Int == expected.1)
        }
        await expectFailure { try await tv.press("Guide") }
        control.replies.append(#"{"STATUS":{"RESULT":"FAILURE"}}"#)
        await expectFailure { try await tv.press("Power") }
        await expectFailure { try await tv.press("Power") }
        precondition(control.requests.count == keys.count + 2 && control.cancelled)

        try await legacyPairing()
        let cancel = MockVizioHTTP(success)
        let pending = remote(MockVizioHTTP(start), cancel)
        try await pending.begin(host: host)
        pending.stop()
        try await Task.sleep(for: .milliseconds(50))
        precondition(cancel.cancelled && cancel.requests.first?.url?.path == "/pairing/cancel")
        let body = try cancel.body(at: 0)
        precondition(body["PAIRING_REQ_TOKEN"] as? Int == 35792)
        await rejectedPairing()
        await rejectedConnections()
        print("VIZIO pairing, reconnect, cancellation and \(keys.count) button mappings passed.")
    }

    private static func legacyPairing() async throws {
        let absent = MockVizioHTTP()
        absent.failure = .cannotConnectToHost
        absent.fingerprint = nil
        let initial = MockVizioHTTP(start)
        let pairedTV = MockVizioHTTP(paired, input)
        let reconnect = MockVizioHTTP(input)
        let tv = remote(absent, initial, pairedTV, reconnect)
        try await tv.begin(host: host)
        let saved = try await tv.finish(code: "0246")
        precondition(saved["port"] == "9000" && absent.cancelled)
        _ = try await tv.connect(host: host, saved: saved)
        for request in initial.requests + pairedTV.requests + reconnect.requests {
            precondition(request.url?.port == 9000)
        }
        tv.stop()
        await expectFailure { try await tv.press("Power") }
        precondition(reconnect.cancelled)
    }

    private static func rejectedPairing() async {
        for reply in [
            "invalid JSON", #"{"STATUS":{"RESULT":"BLOCKED"}}"#, success,
            #"{"STATUS":{"RESULT":"SUCCESS"},"ITEM":{"CHALLENGE_TYPE":2,"PAIRING_REQ_TOKEN":0}}"#
        ] {
            let initial = MockVizioHTTP(reply)
            let tv = remote(initial)
            await expectFailure { try await tv.begin(host: host) }
            precondition(initial.cancelled && initial.requests.count == 1)
        }
        let initial = MockVizioHTTP(start)
        let delayed = MockVizioHTTP(paired)
        let tv = remote(initial, delayed)
        delayed.onSend = { tv.stop() }
        await expectFailure {
            try await tv.begin(host: host)
            _ = try await tv.finish(code: "1234")
        }
        precondition(delayed.cancelled && delayed.requests.count == 1)
        await expectFailure { try await tv.press("Power") }
    }

    private static func rejectedConnections() async {
        let tv = remote()
        await expectFailure { _ = try await tv.connect(host: host, saved: nil) }
        for address in ["8.8.8.8", "127.0.0.1", "192.168.0.34:7345", "tv.local"] {
            await expectFailure { try await tv.begin(host: address) }
        }
        for (key, value) in [("host", "192.168.0.35"), ("port", "80"), ("tlsPin", ""), ("tlsPin", "invalid")] {
            var invalid = record
            invalid[key] = value
            await expectFailure { _ = try await tv.connect(host: host, saved: invalid) }
        }
        let badToken = MockVizioHTTP()
        let invalid = remote(badToken)
        var injected = record
        injected["authToken"] = "token\r\nInjected: true"
        await expectFailure { _ = try await invalid.connect(host: host, saved: injected) }
        precondition(badToken.requests.isEmpty)
        let redirected = MockVizioHTTP(input)
        redirected.status = 307
        let changedHost = MockVizioHTTP(input)
        changedHost.responseURL = URL(string: "https://192.168.0.35:7345/")
        let identity = MockVizioHTTP(input)
        identity.fingerprint = "other-pin"
        let revoked = MockVizioHTTP(#"{"STATUS":{"RESULT":"UNAUTHORIZED"}}"#)
        for connection in [redirected, changedHost, identity, revoked, MockVizioHTTP(success)] {
            let blocked = remote(connection)
            await expectFailure { _ = try await blocked.connect(host: host, saved: record) }
            await expectFailure { try await blocked.press("Power") }
            precondition(connection.cancelled && connection.requests.count == 1)
        }
    }
}
