import Foundation
import Security
import UIKit
import WebKit

enum PairingStore {
    typealias Object = [String: Any]
    private static let query: Object = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Telly",
        kSecAttrAccount as String: "pairedTV"
    ]

    static func library() throws -> TVLibrary {
        var match = query
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { return TVLibrary() }
        guard status == errSecSuccess, let data = result as? Data,
              let object = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw StoreError.failed
        }
        return try TVLibrary(record: object)
    }

    static func save(_ value: Object) throws {
        // Persist only the credentials needed to reconnect. Never store the TV PIN.
        guard let session = value["session"] as? [String: String],
              let host = session["host"], SonyHTTP.isPrivateIPv4(host),
              let model = value["model"] as? String, let id = value["id"] as? String else {
            throw StoreError.failed
        }
        let key = session["fingerprint"] != nil ? "fingerprint" : (session["cookie"] == nil ? "psk" : "cookie")
        guard let token = session[key], !token.isEmpty, token.utf8.count <= 4096 else {
            throw StoreError.failed
        }
        let record: Object = ["session": ["host": host, key: token], "model": model, "id": id]
        try write(record)
    }

    static func write(_ record: Object) throws {
        var list = try library()
        try list.save(record)
        try persist(list)
    }

    static func persist(_ list: TVLibrary) throws {
        guard list.active != nil else { return try clear() }
        let data = try JSONSerialization.data(withJSONObject: list.record)
        let attributes: Object = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.failed }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError.failed
        }
    }

    private enum StoreError: LocalizedError {
        case failed
        var errorDescription: String? { "Could not access the pairing details in Keychain." }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Never forward pairing headers to another host.
        completionHandler(nil)
    }
}

enum SonyHTTP {
    private static let allowedPaths: Set<String> = [
        "/sony/accessControl", "/sony/system", "/sony/IRCC", "/sony/ircc", "/sony/audio"
    ]
    private static let allowedHeaders: Set<String> = [
        "content-type", "authorization", "x-auth-psk", "cookie", "soapaction", "accept"
    ]
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 7
        return URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }()

    static func isPrivateIPv4(_ host: String) -> Bool {
        TVAddress.isPrivateIPv4(host)
    }

    static func send(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let host = payload["host"] as? String, isPrivateIPv4(host),
              let path = payload["path"] as? String, allowedPaths.contains(path),
              let url = URL(string: "http://" + host + path),
              let headers = payload["headers"] as? [String: String],
              let body = payload["body"] as? String, body.utf8.count <= 131072 else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = Data(body.utf8)
        for (name, value) in headers {
            guard allowedHeaders.contains(name.lowercased()), value.utf8.count <= 4096,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw URLError(.badURL)
            }
            request.setValue(value, forHTTPHeaderField: name)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            // Some OS versions surface Sony's initial PIN challenge as a transport error.
            return ["status": 401, "body": "", "cookie": ""]
        }
        guard let http = response as? HTTPURLResponse, http.url == url,
              data.count <= 1_048_576 else { throw URLError(.badServerResponse) }
        return [
            "status": http.statusCode,
            "body": String(decoding: data, as: UTF8.self),
            "cookie": http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        ]
    }
}

@MainActor
final class TVBridge: NSObject, WKScriptMessageHandlerWithReply {
    private let page: URL
    private let discovery = TVDiscovery()
    private let google = GoogleRemote()
    private let controller = TVController()
    private let feedback = UISelectionFeedbackGenerator()

    init(page: URL) { self.page = page }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let origin = message.frameInfo.request.url,
              origin.isFileURL, origin.resolvingSymlinksInPath() == page.resolvingSymlinksInPath(),
              let payload = message.body as? [String: Any],
              let op = payload["op"] as? String else {
            replyHandler(nil, "Request blocked.")
            return
        }
        do {
            switch op {
            case "load":
                replyHandler(try PairingStore.library().currentForUI as Any? ?? NSNull(), nil)
            case "list":
                replyHandler(try PairingStore.library().otherDevices, nil)
            case "select":
                guard let host = payload["host"] as? String else { throw TVLibrary.Failure.invalid }
                var list = try PairingStore.library()
                try list.select(host: host)
                try PairingStore.persist(list)
                controller.stop()
                google.stop()
                replyHandler(list.currentForUI as Any? ?? NSNull(), nil)
            case "notices":
                let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
                if let url { replyHandler(try String(contentsOf: url, encoding: .utf8), nil) }
                else { replyHandler(nil, "Licenses unavailable.") }
            case "brandCancel":
                controller.stop()
                replyHandler(true, nil)
            case "brandStart", "brandFinish", "brandPress", "brandCheck":
                if op == "brandStart" { google.stop() }
                Task {
                    do { replyHandler(try await controller.handle(payload), nil) }
                    catch is URLError {
                        // Some TV protocols carry a token in the URL, never display it.
                        replyHandler(nil, "Check Wi-Fi and the TV address. If the TV changed, pair it again.")
                    } catch {
                        replyHandler(nil, (error as? LocalizedError)?.errorDescription ?? "Couldn’t connect to this TV.")
                    }
                }
            case "save":
                guard let value = payload["value"] as? [String: Any] else {
                    replyHandler(nil, "Missing pairing details.")
                    return
                }
                controller.stop()
                try PairingStore.save(value)
                replyHandler(true, nil)
            case "tvStart", "tvCode", "tvCheck", "tvKey", "tvCancel":
                google.handle(payload) { value, problem in replyHandler(value,problem) }
            case "clear":
                controller.stop()
                google.stop()
                var list = try PairingStore.library()
                list.forgetCurrent()
                try PairingStore.persist(list)
                if !list.hasGoogleTV { try TVIdentity.forget() }
                replyHandler(list.currentForUI as Any? ?? NSNull(), nil)
            case "haptic":
                feedback.selectionChanged()
                replyHandler(true, nil)
            case "discover":
                discovery.find { replyHandler($0, nil) }
            case "request":
                Task {
                    do { replyHandler(try await SonyHTTP.send(payload), nil) }
                    catch { replyHandler(nil, error.localizedDescription) }
                }
            default:
                replyHandler(nil, "Unsupported action.")
            }
        } catch {
            replyHandler(nil, error.localizedDescription)
        }
    }
}
