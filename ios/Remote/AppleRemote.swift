import Foundation
import SwiftATV

/// Apple TV Companion Link. Discovery supplies the service port, which can
/// change after a restart. Only the bridge persists the returned Keychain record.
@MainActor
final class AppleRemote {
    private enum Failure: LocalizedError {
        case address, pairing, code, expired, credentials, disconnected, power, busy

        var errorDescription: String? {
            switch self {
            case .address: return "Select the Apple TV from nearby devices to check its address and port."
            case .pairing: return "Couldn’t pair with Apple TV. Request a new code and check the TV screen."
            case .code: return "Enter the four digits shown on Apple TV."
            case .expired: return "Request a new Apple TV code."
            case .credentials: return "Pair this Apple TV again to restore access."
            case .disconnected: return "Wake Apple TV and check Wi-Fi. If it restarted, find nearby TVs again."

            case .power: return "Apple TV didn’t report its power state. Press Home to wake it."
            case .busy: return "Wait for the previous button press to finish."
            }
        }
    }

    private struct Pairing {
        let host: String
        let port: Int
        let settings: ATVSettings
        let handler: any PairingHandler
    }

    private var generation = UUID()
    private var pairing: Pairing?
    private var codeTimeout: Task<Void, Never>?
    private var device: (any AppleTVDevice)?
    private var sending = false

    func stop() {
        generation = UUID()
        codeTimeout?.cancel()
        codeTimeout = nil
        let handler = pairing?.handler
        let connected = device
        pairing = nil
        device = nil
        sending = false
        Task {
            await handler?.close()
            await connected?.close()
        }
    }

    private static func configuration(host: String, port: Int) throws -> AppleTVConfiguration {
        guard TVAddress.isPrivateIPv4(host), (1...65535).contains(port) else { throw Failure.address }
        let service = ServiceInfo(protocol: .companion, port: port, pairingRequirement: .mandatory)
        return AppleTVConfiguration(address: host, name: "Apple TV", services: [service])
    }

    func begin(host: String, port: Int) async throws {
        try Task.checkCancellation()
        stop()
        let id = generation
        let config = try Self.configuration(host: host, port: port)
        // A fresh local identity per pairing, independent of the phone’s network identifiers.
        let address = "02:" + (0..<5).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }
            .joined(separator: ":")
        let identity = ClientIdentitySettings(name: "Telly iPhone", macAddress: address, deviceID: address)
        let settings = ATVSettings(clientIdentity: identity)
        do {
            let handler = try await ATVClient.pair(config, protocol: .companion, settings: settings)
            guard generation == id, !Task.isCancelled else {
                await handler.close()
                throw CancellationError()
            }
            pairing = Pairing(host: host, port: port, settings: settings, handler: handler)
            try await handler.begin()
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            codeTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                guard let self, self.generation == id else { return }
                self.stop()
            }
        } catch {
            guard generation == id else { throw CancellationError() }
            stop()
            throw Self.translate(error)
        }
    }

    func finish(code: String) async throws -> [String: String] {
        guard let pairing, let codeTimeout else { throw Failure.expired }
        guard code.utf8.count == 4, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw Failure.code
        }
        codeTimeout.cancel()
        self.codeTimeout = nil
        let id = generation
        var settings = pairing.settings
        do {
            try await pairing.handler.pin(code)
            guard generation == id, !Task.isCancelled else { throw CancellationError() }
            let result = try await pairing.handler.finish()
            guard generation == id, !Task.isCancelled else { throw CancellationError() }
            settings.apply(result)
            self.pairing = nil
            await pairing.handler.close()
        } catch {
            guard generation == id else { throw CancellationError() }
            stop()
            throw Self.translate(error, fallback: .pairing)
        }
        guard generation == id, !Task.isCancelled else { throw CancellationError() }
        return try await open(host: pairing.host, port: pairing.port, settings: settings)
    }

    func connect(host: String, saved: [String: String]?) async throws -> [String: String] {
        try Task.checkCancellation()
        stop()
        guard let saved, saved["host"] == host, let port = saved["port"].flatMap(Int.init),
              let record = saved["credentials"], record.utf8.count <= 4096,
              let data = Data(base64Encoded: record),
              let settings = try? JSONDecoder().decode(ATVSettings.self, from: data) else {
            throw Failure.credentials
        }
        return try await open(host: host, port: port, settings: settings)
    }

    private func open(host: String, port: Int, settings: ATVSettings) async throws -> [String: String] {
        let id = generation
        let config = try Self.configuration(host: host, port: port)
        guard config.service(for: .companion)?.effectivePairingStatus(settings: settings) == .paired,
              let data = try? JSONEncoder().encode(settings) else { throw Failure.credentials }
        do {
            // Verify the paired Apple TV before saving. Avoid the AirPlay and MRP fallback paths.
            let options = ConnectOptions(protocols: [.companion])
            let result = try await ATVClient.connect(config, options: options, settings: settings)
            guard generation == id, !Task.isCancelled else {
                await result.device.close()
                throw CancellationError()
            }
            device = result.device
            return [
                "host": host, "port": String(port), "model": config.name,
                "credentials": data.base64EncodedString()
            ]
        } catch {
            guard generation == id else { throw CancellationError() }
            throw Self.translate(error)
        }
    }

    func press(_ key: String) async throws {
        try Task.checkCancellation()
        guard let device else { throw Failure.disconnected }
        guard !sending else { throw Failure.busy }
        let id = generation
        sending = true
        defer { if generation == id { sending = false } }

        let remote = device.remoteControl
        do {
            switch key {
            case "Up": try await remote.up()
            case "Down": try await remote.down()
            case "Left": try await remote.left()
            case "Right": try await remote.right()
            case "Confirm": try await remote.select()
            case "Return", "Menu", "Exit": try await remote.menu()
            case "Home": try await remote.home()
            case "ControlCenter": try await remote.homeHold()
            case "VolumeUp": try await remote.volumeUp()
            case "VolumeDown": try await remote.volumeDown()
            case "ChannelUp": try await remote.channelUp()
            case "ChannelDown": try await remote.channelDown()
            case "Guide": try await remote.guide()
            case "PlayPause": try await remote.playPause()
            case "Play": try await remote.play()
            case "Pause": try await remote.pause()
            case "Forward": try await remote.skipForward(interval: 10)
            case "Rewind": try await remote.skipBackward(interval: 10)
            case "Power":
                let state = await device.power.powerState
                guard generation == id, !Task.isCancelled else { throw CancellationError() }
                switch state {
                case .off: try await device.power.turnOn()
                case .on: try await device.power.turnOff()
                default: throw Failure.power
                }
            default: throw TVCommandError.unsupported
            }
            guard generation == id else { throw CancellationError() }
        } catch {
            guard generation == id else { throw CancellationError() }
            throw Self.translate(error)
        }
    }

    // Library diagnostics can include identifiers and connection details.
    private static func translate(_ error: Error, fallback: Failure = .disconnected) -> Error {
        if error is TVCommandError || error is CancellationError || error is Failure { return error }
        guard let error = error as? ATVError else { return fallback }
        switch error {
        case .operationCancelled: return CancellationError()
        case .invalidCredentials, .noCredentials: return Failure.credentials
        case .authenticationFailed: return fallback == .pairing ? Failure.pairing : Failure.credentials
        case .pairingFailed, .backOff, .blocked: return Failure.pairing
        case .notSupported: return TVCommandError.unsupported
        default: return fallback
        }
    }
}
