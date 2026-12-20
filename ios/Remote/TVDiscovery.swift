import Darwin
import Foundation

/// Browse only advertised services. A device name is a hint, never authorization.
struct TVAdvertisement {
    let name: String
    let kind: String
    let priority: Int

    init?(type: String, name: String, txt: [String: String]) {
        let txt = Dictionary(txt.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let title = txt["fn"] ?? name
        self.name = String(title.prefix(70))
        let model = [txt["manufacturer"], txt["model"], txt["am"], txt["rpmd"], txt["md"]]
            .compactMap { $0?.lowercased() }.joined(separator: " ")
        let combined = model + " " + title.lowercased()
        if type.hasPrefix("_androidtvremote2.") {
            kind = "google"; priority = 4
        } else if type.hasPrefix("_viziocast.") {
            kind = "vizio"; priority = 4
        } else if type.hasPrefix("_companion-link.") || type.hasPrefix("_airplay.") {
            if model.contains("appletv") || model.contains("apple tv") {
                kind = "apple"; priority = 3
            } else if combined.contains("samsung") || model.contains("tizen") {
                kind = "samsung"; priority = 3
            } else if combined.contains("webos") || combined.contains("lg tv") || model.hasPrefix("lg") {
                kind = "lg"; priority = 3
            } else if combined.contains("vizio") {
                kind = "vizio"; priority = 3
            } else { return nil }
        } else if type.hasPrefix("_googlecast.") {
            if combined.contains("vizio") { kind = "vizio" }
            else if combined.contains("webos") || combined.contains("lg tv") { kind = "lg" }
            else { kind = "google" }
            priority = 1
        } else { return nil }
    }
}

final class TVDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let services = ["_androidtvremote2", "_googlecast", "_companion-link", "_airplay", "_viziocast"]
    private var browsers: [NetServiceBrowser] = []
    private var companionPorts: [String: Int] = [:]
    private var resolving: [NetService] = []
    private var found: [String: TVAdvertisement] = [:]
    private var pending: [([[String: String]]) -> Void] = []

    func find(completion: @escaping ([[String: String]]) -> Void) {
        // The browser and its service delegates share the main run loop.
        pending.append(completion)
        guard pending.count == 1 else { return }
        for service in services {
            let browser = NetServiceBrowser()
            browsers.append(browser)
            browser.delegate = self
            browser.searchForServices(ofType: service + "._tcp.", inDomain: "local.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.finish() }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService,
                           moreComing: Bool) {
        guard !pending.isEmpty else { return }
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard !pending.isEmpty else { return }
        let txt = sender.txtRecordData().map(NetService.dictionary(fromTXTRecord:))?
            .compactMapValues { String(data: $0, encoding: .utf8) } ?? [:]
        let ad = TVAdvertisement(type: sender.type, name: sender.name, txt: txt)
        for address in sender.addresses ?? [] {
            var ip = sockaddr_in()
            guard address.count >= MemoryLayout<sockaddr_in>.size else { continue }
            _ = withUnsafeMutableBytes(of: &ip) { address.copyBytes(to: $0) }
            guard ip.sin_family == sa_family_t(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ip.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let host = String(cString: buffer)
            guard TVAddress.isPrivateIPv4(host) else { continue }
            if sender.type.hasPrefix("_companion-link."), (1024...65535).contains(sender.port) {
                companionPorts[host] = sender.port
            }
            if let ad, ad.priority > (found[host]?.priority ?? 0) { found[host] = ad }
        }
    }

    private func finish() {
        for browser in browsers {
            browser.delegate = nil
            browser.stop()
        }
        browsers.removeAll()
        for service in resolving {
            service.delegate = nil
            service.stop()
        }
        resolving.removeAll()
        let results = found.sorted { $0.value.name < $1.value.name }.map { host, ad in
            var row = ["host": host, "name": ad.name, "brand": ad.kind]
            if ad.kind == "apple", let port = companionPorts[host] { row["port"] = String(port) }
            return row
        }
        companionPorts.removeAll()
        found.removeAll()
        let callbacks = pending
        pending.removeAll()
        for completion in callbacks { completion(results) }
    }
}
