import Foundation

@MainActor
private final class MockPhilips {
    static let system = #"{"name":"Living room","model":"37PFL9604H/12","serialnumber":"example-987","softwareversion":"1.0"}"#
    var body = system
    var status = 200
    var responseURL: URL?
    var requests: [URLRequest] = []
    var beforeReply: (() async -> Void)?

    func load(_ session: URLSession, _ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = session.configuration
        precondition(!config.allowsCellularAccess && !config.httpShouldSetCookies)
        precondition(config.httpCookieStorage == nil && config.urlCredentialStorage == nil && config.urlCache == nil)
        precondition(session.delegate is LocalTVTrust)
        precondition(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Authorization") == nil)
        requests.append(request)
        await beforeReply?()
        let response = HTTPURLResponse(url: responseURL ?? request.url!, statusCode: status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

@main @MainActor
struct PhilipsTests {
    static let host = "192.168.1.25"

    static func expectFailure(line: UInt = #line, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            fatalError("Expected error at line \(line)")
        } catch {
            precondition(!error.localizedDescription.contains("example-987"))
        }
    }

    static func main() async throws {
        let mock = MockPhilips()
        let remote = PhilipsRemote(load: mock.load)
        for invalid in ["192.168.1.25:80", "10.0.0.5@127.0.0.1", "example.com", "8.8.8.8", "127.0.0.1"] {
            await expectFailure { _ = try await remote.connect(host: invalid, saved: nil) }
        }
        await expectFailure { try await remote.press("Power") }
        precondition(mock.requests.isEmpty)

        mock.beforeReply = { await expectFailure { try await remote.press("Home") } }
        let saved = try await remote.connect(host: host, saved: nil)
        mock.beforeReply = nil
        precondition(mock.requests.count == 1)
        let get = mock.requests[0]
        precondition(get.url?.absoluteString == "http://\(host):1925/1/system")
        precondition(get.httpMethod == "GET" && get.httpBody == nil)
        precondition(saved.count == 3 && saved["host"] == host && saved["model"] == "Philips 37PFL9604H/12")
        precondition(Data(base64Encoded: saved["tvID"]!)?.count == 32)
        precondition(!saved.values.contains("example-987"))

        var keys = [
            "Power": "Standby", "VolumeUp": "VolumeUp", "VolumeDown": "VolumeDown", "Mute": "Mute",
            "Home": "Home", "Menu": "Options", "Return": "Back", "Input": "Source", "Display": "Info",
            "Up": "CursorUp", "Down": "CursorDown", "Left": "CursorLeft", "Right": "CursorRight",
            "Confirm": "Confirm", "ChannelUp": "ChannelStepUp", "ChannelDown": "ChannelStepDown",
            "PlayPause": "PlayPause", "Play": "PlayPause", "Pause": "Pause",
            "Rewind": "Rewind", "Forward": "FastForward",
            "Subtitle": "Subtitle", "Dot": "Dot"
        ]
        for digit in 0...9 { keys["Num\(digit)"] = "Digit\(digit)" }
        mock.body = ""
        for (key, command) in keys {
            try await remote.press(key)
            let post = mock.requests.last!
            precondition(post.url?.absoluteString == "http://\(host):1925/1/input/key")
            precondition(post.httpMethod == "POST" && post.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let payload = try JSONDecoder().decode([String: String].self, from: post.httpBody!)
            precondition(payload == ["key": command])
        }
        for badKey in ["Guide", "Exit", "Standby", "Up\nDown"] {
            await expectFailure { try await remote.press(badKey) }
        }
        precondition(mock.requests.count == keys.count + 1)
        mock.requests.removeAll()
        mock.body = MockPhilips.system.replacingOccurrences(of: "1.0", with: "1.2")
        let resumed = try await remote.connect(host: host, saved: saved)
        precondition(resumed == saved && mock.requests.count == 1)
        mock.status = 403
        await expectFailure { try await remote.press("Power") }
        await expectFailure { try await remote.press("Home") }
        precondition(mock.requests.count == 2 && mock.requests.last?.httpMethod == "POST")

        mock.requests.removeAll()
        await expectFailure { _ = try await remote.connect(host: "192.168.1.26", saved: saved) }
        await expectFailure { _ = try await remote.connect(host: host, saved: ["host": host]) }
        precondition(mock.requests.isEmpty)
        mock.status = 200
        mock.body = MockPhilips.system.replacingOccurrences(of: "example-987", with: "other-987")
        await expectFailure { _ = try await remote.connect(host: host, saved: saved) }
        await expectFailure { try await remote.press("Home") }

        for body in [
            "bad json", "{}", #"{"model":"37PFL","serialnumber":"example-987"}"#,
            MockPhilips.system.replacingOccurrences(of: "37PFL9604H/12", with: "<script>123</script>"),
            MockPhilips.system.replacingOccurrences(of: "example-987", with: "00000000"),
            MockPhilips.system.dropLast() + #","api_version":{"Major":6}}"#,
            MockPhilips.system.dropLast() + #","model_encrypted":"abc"}"#,
            MockPhilips.system.dropLast() + #","featuring":{"systemfeatures":{"pairing_type":"digest_auth_pairing"}}}"#
        ] {
            mock.body = body
            await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
            await expectFailure { try await remote.press("VolumeUp") }
        }
        mock.body = MockPhilips.system
        for status in [301, 401, 403, 404, 503] {
            mock.status = status
            await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
        }
        mock.status = 200
        mock.responseURL = URL(string: "http://192.168.1.26:1925/1/system")
        await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
        mock.responseURL = nil
        mock.beforeReply = { remote.stop() }
        await expectFailure { _ = try await remote.connect(host: host, saved: nil) }
        await expectFailure { try await remote.press("Home") }
        precondition(mock.requests.allSatisfy { $0.httpMethod == "GET" && $0.url == get.url })
        print("Philips JointSpace v1 identity, locked TVs, cancellation and \(keys.count) button mappings passed.")
    }
}
