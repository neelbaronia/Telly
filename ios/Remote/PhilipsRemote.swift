import CryptoKit
import Foundation

/// The documented JointSpace v1 interface is enabled on the TV. It has no PIN or TLS.
@MainActor
final class PhilipsRemote {
    private enum Failure: LocalizedError {
        case disconnected, wrongTV, unavailable, rejected

        var errorDescription: String? {
            switch self {
            case .disconnected: return "Check the Philips TV’s local address and reconnect."
            case .wrongTV: return "The TV at this address has changed. Check the address and connect again."
            case .unavailable: return "Enable JointSpace on the Philips TV. Only older TVs with JointSpace v1 are supported."

            case .rejected: return "The Philips TV didn’t accept this button. Check the TV and reconnect."
            }
        }
    }

    private static let keys = [
        "Power": "Standby", "Input": "Source", "Home": "Home", "Return": "Back",
        "Up": "CursorUp", "Down": "CursorDown", "Left": "CursorLeft", "Right": "CursorRight",
        "Confirm": "Confirm", "Menu": "Options", "Display": "Info", "Subtitle": "Subtitle",
        "VolumeUp": "VolumeUp", "VolumeDown": "VolumeDown", "Mute": "Mute",
        "ChannelUp": "ChannelStepUp", "ChannelDown": "ChannelStepDown", "Dot": "Dot",
        "PlayPause": "PlayPause", "Play": "PlayPause", "Pause": "Pause",
        "Rewind": "Rewind", "Forward": "FastForward",
        "Num0": "Digit0", "Num1": "Digit1", "Num2": "Digit2", "Num3": "Digit3", "Num4": "Digit4",
        "Num5": "Digit5", "Num6": "Digit6", "Num7": "Digit7", "Num8": "Digit8", "Num9": "Digit9"
    ]

    typealias Load = @MainActor (URLSession, URLRequest) async throws -> (Data, URLResponse)
    private let load: Load
    private var session: URLSession?
    private var verifiedHost: String?

    init(load: @escaping Load = { session, request in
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
    }) {
        self.load = load
    }

    deinit { session?.invalidateAndCancel() }

    func stop() {
        verifiedHost = nil
        session?.invalidateAndCancel()
        session = nil
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        stop()
        guard TVAddress.isPrivateIPv4(host) else { throw Failure.disconnected }
        if let saved {
            guard saved["host"] == host, let id = saved["tvID"],
                  Data(base64Encoded: id)?.count == 32 else { throw Failure.wrongTV }
        }
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        let http = URLSession(configuration: config, delegate: LocalTVTrust(host: host, pin: nil), delegateQueue: nil)
        session = http
        do {
            let data = try await request(http, host: host)
            guard session === http else { throw CancellationError() }
            let (model, id) = try Self.identity(data)
            if let saved, saved["tvID"] != id { throw Failure.wrongTV }
            verifiedHost = host
            return ["host": host, "model": "Philips " + model, "tvID": id]
        } catch {
            if session === http { stop() }
            throw error
        }
    }

    private static func identity(_ data: Data) throws -> (String, String) {
        typealias Object = [String: Any]
        guard let info = try? JSONSerialization.jsonObject(with: data) as? Object,
              let model = info["model"] as? String, let serial = info["serialnumber"] as? String,
              let version = info["softwareversion"] as? String, !version.isEmpty,
              (1...64).contains(model.utf8.count), (5...64).contains(serial.utf8.count),
              model.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || " /._-".contains($0)) }),
              model.contains(where: \.isLetter), model.contains(where: \.isNumber),
              serial.utf8.allSatisfy({ (33...126).contains($0) }), Set(serial).count > 1
        else { throw Failure.unavailable }

        // Newer sets can expose /1/system even when commands require secured pairing.
        let features = (info["featuring"] as? Object)?["systemfeatures"] as? Object
        guard info["api_version"] == nil || (info["api_version"] as? Object)?["Major"] as? Int == 1,
              !info.keys.contains(where: { $0.hasSuffix("_encrypted") }),
              info["pairing_type"] == nil, info["secured_transport"] == nil,
              features?["pairing_type"] == nil, features?["secured_transport"] == nil
        else { throw Failure.unavailable }

        // Detect address reuse on reconnect without saving the TV's raw serial number.
        let digest = SHA256.hash(data: Data((model + "\0" + serial).utf8))
        return (model, Data(digest).base64EncodedString())
    }

    func press(_ key: String) async throws {
        guard let code = Self.keys[key] else { throw TVCommandError.unsupported }
        guard let http = session, let host = verifiedHost else { throw Failure.disconnected }
        do {
            _ = try await request(http, host: host, code: code)
        } catch {
            if session === http { stop() }
            throw error
        }
    }

    private func request(_ http: URLSession, host: String, code: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        let path = code == nil ? "/1/system" : "/1/input/key"
        guard let url = URL(string: "http://\(host):1925\(path)") else { throw Failure.disconnected }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        if let code {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["key": code])
        }
        let (data, response) = try await load(http, request)
        try Task.checkCancellation()
        guard session === http else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.url == url, response.statusCode == 200
        else { throw code == nil ? Failure.unavailable : Failure.rejected }
        return data
    }
}
