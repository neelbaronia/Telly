import CryptoKit
import Foundation
import Security

enum TVCommandError: LocalizedError {
    case unsupported
    var errorDescription: String? { "This button isn’t available on the current TV or app." }
}

enum TVAddress {
    static func isPrivateIPv4(_ host: String) -> Bool {
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 15, pieces.count == 4 else { return false }
        let bytes = pieces.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map({ String($0) }).joined(separator: ".") == host else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }
}

/// Trust on first pairing, scoped to one user-selected TV. On reconnect we require
/// its exact leaf certificate before any HTTP headers or WebSocket token can leave.
final class LocalTVTrust: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let host: String
    private let pin: String?
    private let lock = NSLock()
    private var observed: String?
    private let opened: @Sendable (Result<Void, Error>) -> Void
    var fingerprint: String? {
        lock.lock()
        defer { lock.unlock() }
        return observed
    }

    init(host: String, pin: String?, opened: @escaping @Sendable (Result<Void, Error>) -> Void = { _ in }) {
        self.host = host
        self.pin = pin
        self.opened = opened
    }

    private func accept(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return false }
        let digest = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)).base64EncodedString()
        lock.lock()
        defer { lock.unlock() }
        guard pin == nil || pin == digest, observed == nil || observed == digest else { return false }
        observed = digest
        return true
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              TVAddress.isPrivateIPv4(host), space.host == host,
              let trust = space.serverTrust, accept(trust) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol proto: String?) {
        opened(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        opened(.failure(error ?? URLError(.networkConnectionLost)))
    }
}

@MainActor
protocol TVSocket: AnyObject {
    var fingerprint: String? { get }
    func open(url: URL, pin: String?, timeout: TimeInterval) async throws
    func read(timeout: TimeInterval) async throws -> String
    func send(_ text: String) async throws
    func close()
}

@MainActor
final class LocalTVSocket: TVSocket {
    private var trust: LocalTVTrust?
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var opening: CheckedContinuation<Void, Error>?
    private var generation = UUID()
    var fingerprint: String? { trust?.fingerprint }

    private func resolve(_ result: Result<Void, Error>) {
        let pending = opening
        opening = nil
        pending?.resume(with: result)
    }

    private func deadline(_ seconds: TimeInterval) -> DispatchWorkItem {
        let timer = DispatchWorkItem { [weak self, weak socket] in
            guard let self, let socket, socket === self.socket else { return }
            self.resolve(.failure(URLError(.timedOut)))
            self.close()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
        return timer
    }

    func open(url: URL, pin: String?, timeout: TimeInterval) async throws {
        close()
        guard url.scheme == "wss", let host = url.host, TVAddress.isPrivateIPv4(host),
              url.port == 8002 || url.port == 3001,
              url.user == nil, url.password == nil, url.fragment == nil else { throw URLError(.badURL) }
        let id = generation
        let delegate = LocalTVTrust(host: host, pin: pin) { [weak self] result in
            Task { @MainActor in
                guard self?.generation == id else { return }
                self?.resolve(result)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.allowsCellularAccess = false
        let connection = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = connection.webSocketTask(with: url)
        task.maximumMessageSize = 256 * 1024
        trust = delegate
        session = connection
        socket = task
        let timer = deadline(timeout)
        defer { timer.cancel() }
        do {
            try await withCheckedThrowingContinuation { continuation in
                opening = continuation
                task.resume()
            }
            guard task === socket, fingerprint != nil else { throw URLError(.secureConnectionFailed) }
        } catch {
            if task === socket { close() }
            throw error
        }
    }

    func read(timeout: TimeInterval) async throws -> String {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        let timer = deadline(timeout)
        defer { timer.cancel() }
        let frame = try await socket.receive()
        guard socket === self.socket else { throw CancellationError() }
        switch frame {
        case .string(let string): return string
        case .data(let data):
            if let text = String(data: data, encoding: .utf8) { return text }
            fallthrough
        @unknown default: throw URLError(.cannotDecodeContentData)
        }
    }

    func send(_ text: String) async throws {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        let timer = deadline(6)
        defer { timer.cancel() }
        try await socket.send(.string(text))
    }

    func close() {
        generation = UUID()
        resolve(.failure(CancellationError()))
        socket?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        socket = nil
        session = nil
        trust = nil
    }
}
