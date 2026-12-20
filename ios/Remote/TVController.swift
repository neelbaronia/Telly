import Foundation

@MainActor
protocol TVAdapter: AnyObject {
    func connect(host: String, saved: [String: String]?) async throws -> [String: String]
    func press(_ key: String) async throws
    func stop()
}

extension LGRemote: TVAdapter {}
extension SamsungRemote: TVAdapter {}
extension VizioRemote: TVAdapter {}
extension AppleRemote: TVAdapter {}
extension PhilipsRemote: TVAdapter {}
extension PanasonicRemote: TVAdapter {}

/// Keep long-lived channels native. Only a confirmed connection may replace the
/// last working pairing. The web view receives a display name and destination.
@MainActor
final class TVController {
    typealias Object = [String: Any]
    enum Brand: String {
        case samsung, lg, vizio, apple, philips, panasonic

        @MainActor func makeAdapter() -> any TVAdapter {
            switch self {
            case .samsung: return SamsungRemote()
            case .lg: return LGRemote()
            case .vizio: return VizioRemote()
            case .apple: return AppleRemote()
            case .philips: return PhilipsRemote()
            case .panasonic: return PanasonicRemote()
            }
        }
    }
    private struct Target: Equatable {
        let brand: Brand
        let host: String
    }
    private enum Failure: LocalizedError {
        case invalid, expired, unpaired, cancelled

        var errorDescription: String? {
            switch self {
            case .invalid: return "Check the TV type and local address."
            case .expired: return "Return to setup and request a new code."
            case .unpaired: return "Pair this TV first."
            case .cancelled: return "Pairing was cancelled."
            }
        }
    }
    private var active: Target?
    private var awaitingPIN: Target?
    private var adapter: (any TVAdapter)?
    private var generation = UUID()

    func stop() {
        generation = UUID()
        active = nil
        awaitingPIN = nil
        adapter?.stop()
        adapter = nil
    }

    func handle(_ payload: Object) async throws -> Object {
        guard let op = payload["op"] as? String, let kind = payload["brand"] as? String,
              let brand = Brand(rawValue: kind), let host = payload["host"] as? String,
              TVAddress.isPrivateIPv4(host) else { throw Failure.invalid }
        let target = Target(brand: brand, host: host)
        if op == "brandPress" {
            guard let key = payload["key"] as? String else { throw Failure.invalid }
            if active != target { _ = try await connect(target, fresh: false) }
            guard let adapter, active == target else { throw Failure.unpaired }
            do {
                try await adapter.press(key)
                return [:]
            } catch let error as TVCommandError {
                return ["notice": error.localizedDescription]
            } catch {
                // The TV may have received a toggle before a disconnect. Reconnect
                // on the next user action, never automatically repeat that command.
                if self.adapter === adapter { stop() }
                throw error
            }
        }
        if op == "brandStart" && (brand == .vizio || brand == .apple) {
            stop()
            let id = generation
            let driver = brand.makeAdapter()
            adapter = driver
            if let apple = driver as? AppleRemote {
                let port = payload["port"] as? Int ?? 49153
                guard (1024...65535).contains(port) else { throw Failure.invalid }
                try await apple.begin(host: host, port: port)
            } else if let vizio = driver as? VizioRemote {
                try await vizio.begin(host: host)
            }
            guard generation == id else { throw Failure.cancelled }
            awaitingPIN = target
            return ["needsPIN": true]
        }
        if op == "brandFinish" {
            guard let code = payload["code"] as? String, awaitingPIN == target else { throw Failure.expired }
            let id = generation
            let credentials: [String: String]
            if let apple = adapter as? AppleRemote {
                credentials = try await apple.finish(code: code)
            } else if let vizio = adapter as? VizioRemote {
                credentials = try await vizio.finish(code: code)
            } else { throw Failure.expired }
            return try commit(credentials, to: target, generation: id)
        }
        guard op == "brandStart" || op == "brandCheck" else { throw Failure.invalid }
        return try await connect(target, fresh: op == "brandStart", port: payload["port"] as? Int)
    }

    private func connect(_ target: Target, fresh: Bool, port: Int? = nil) async throws -> Object {
        stop()
        let id = generation
        var saved: [String: String]?
        if !fresh {
            guard let row = try PairingStore.library().active,
                  let session = row["session"] as? [String: String],
                  session["host"] == target.host, session["brand"] == target.brand.rawValue,
                  let record = row["credentials"] as? [String: String],
                  record["host"] == target.host else { throw Failure.unpaired }
            saved = record
        }
        let driver = target.brand.makeAdapter()
        adapter = driver
        var candidate = saved
        if target.brand == .apple, let port, (1024...65535).contains(port) {
            candidate?["port"] = String(port)
        }
        let credentials = try await driver.connect(host: target.host, saved: candidate)
        return try commit(credentials, to: target, generation: id, unchanged: saved == credentials)
    }

    private func commit(_ credentials: [String: String], to target: Target, generation id: UUID,
                        unchanged: Bool = false) throws -> Object {
        guard id == generation else { throw Failure.cancelled }
        guard credentials["host"] == target.host, let model = credentials["model"],
              !model.isEmpty, model.utf8.count <= 256 else { throw Failure.invalid }
        let session = ["host": target.host, "brand": target.brand.rawValue]
        var row: Object = ["session": session, "model": model, "id": target.brand.rawValue]
        if !unchanged {
            row["credentials"] = credentials
            try PairingStore.write(row)
            row.removeValue(forKey: "credentials")
        }
        active = target
        awaitingPIN = nil
        return row
    }
}
