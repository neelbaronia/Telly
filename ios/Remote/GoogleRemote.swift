import CryptoKit
import Foundation
import Network
import Security

/// Android TV Remote Service v2. Only the explicit pairing screen can
/// initiate trust. Reconnects are pinned to the TV key confirmed by its code.
@MainActor
final class GoogleRemote {
  typealias Reply = (Any?, String?) -> Void
  private var generation = UUID()
  private var channel: NWConnection?
  private var inbox = Data()
  private var host = ""
  private var mode = Mode.idle
  private var clientKey = Data()
  private var serverKey = Data()
  private var deviceName = "Google TV"
  private var features = 0
  private var timer: DispatchWorkItem?
  private var pending: Reply?
  private var nextKey: String?
  private enum Mode { case idle, pairing, waiting, confirming, connecting, ready }
  private enum Failure: Error { case invalid }
  private var fingerprint: String { Data(SHA256.hash(data: serverKey)).base64EncodedString() }
  private let retry = "TV connection ended. Check Wi-Fi and try again."

  // Extract the two unsigned RSA public numbers from the PKCS#1
  // representation supplied by Security.framework for Google's pairing format.
  private static func publicBytes(_ cert: SecCertificate) -> Data? {
    guard let key = SecCertificateCopyKey(cert),
      let attr = SecKeyCopyAttributes(key) as? [String: Any],
      attr[kSecAttrKeyType as String] as? String == (kSecAttrKeyTypeRSA as String),
      let data = SecKeyCopyExternalRepresentation(key, nil) as Data?
    else { return nil }
    var i = 0
    func header(_ tag: UInt8) -> Int? {
      guard i + 2 <= data.count, data[i] == tag else { return nil }
      var n = Int(data[i + 1])
      i += 2
      if n >= 128 {
        let count = n - 128
        guard (1...3).contains(count), i + count <= data.count else { return nil }
        n = 0
        for _ in 0..<count {
          n = n * 256 + Int(data[i])
          i += 1
        }
      }
      return n > 0 && n <= data.count - i ? n : nil
    }
    guard let total = header(48), total + i == data.count else { return nil }
    var out = Data()
    for _ in 0..<2 {
      guard let n = header(2) else { return nil }
      out.append(contentsOf: data[i..<(i + n)].drop(while: { $0 == 0 }))
      i += n
    }
    return i == data.count && !out.isEmpty ? out : nil
  }

  func stop(_ error: String = "Request cancelled.") {
    timer?.cancel()
    timer = nil
    generation = UUID()
    channel?.stateUpdateHandler = nil
    channel?.cancel()
    channel = nil
    mode = .idle
    inbox.removeAll()
    nextKey = nil
    serverKey = Data()
    let finish = pending
    pending = nil
    finish?(nil, error)
  }
  private func timeout(_ seconds: Double) {
    timer?.cancel()
    let job = DispatchWorkItem { [weak self] in
      self?.stop("Connection timed out. Request a new TV code or reconnect.")
    }
    timer = job
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: job)
  }
  private func finish(_ value: Any) {
    timer?.cancel()
    timer = nil
    let callback = pending
    pending = nil
    callback?(value, nil)
  }
  func handle(_ message: [String: Any], reply: @escaping Reply) {
    guard let op = message["op"] as? String else {
      reply(nil, "Missing operation.")
      return
    }
    if op == "tvCancel" {
      if mode == .pairing || mode == .waiting || mode == .confirming { stop() }
      reply(true, nil)
      return
    }
    guard let ip = message["host"] as? String, SonyHTTP.isPrivateIPv4(ip), pending == nil else {
      reply(nil, "Check the TV address and try again.")
      return
    }
    switch op {
    case "tvStart":
      open(ip, pin: nil, key: nil, reply: reply)
    case "tvCode":
      guard mode == .waiting, host == ip, !serverKey.isEmpty else {
        reply(nil, "Request a fresh code from Google TV.")
        return
      }
      guard let code = message["code"] as? String, code.utf8.count == 6,
        code.allSatisfy({ $0.isASCII && $0.isHexDigit }),
        let check = UInt8(code.prefix(2), radix: 16),
        let a = UInt8(code.dropFirst(2).prefix(2), radix: 16),
        let b = UInt8(code.suffix(2), radix: 16)
      else {
        reply(nil, "Enter the six characters from the TV.")
        return
      }
      let proof = Data(SHA256.hash(data: clientKey + serverKey + Data([a, b])))
      guard proof.first == check else {
        reply(nil, "The code doesn’t match. Check the TV screen.")
        return
      }
      pending = reply
      mode = .confirming
      timeout(9)
      send(TVMessages.secret(proof))
    case "tvCheck", "tvKey":
      guard let pin = message["fingerprint"] as? String, Data(base64Encoded: pin)?.count == 32
      else {
        reply(nil, "Pair this TV first.")
        return
      }
      let key = message["key"] as? String
      if op == "tvKey" && key == nil {
        reply(nil, "Missing key.")
        return
      }
      if mode == .ready, host == ip, fingerprint == pin, channel?.state == .ready {
        pending = reply
        nextKey = key
        respond()
      } else {
        open(ip, pin: pin, key: key, reply: reply)
      }
    default: reply(nil, "Unknown TV operation.")
    }
  }

  private func open(_ ip: String, pin: String?, key: String?, reply: @escaping Reply) {
    stop()
    host = ip
    pending = reply
    nextKey = key
    mode = pin == nil ? .pairing : .connecting
    deviceName = "Google TV"
    features = 0
    do {
      let identity = try TVIdentity.loadOrCreate()
      var cert: SecCertificate?
      guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert,
        let bytes = Self.publicBytes(cert), let local = sec_identity_create(identity)
      else { throw Failure.invalid }
      clientKey = bytes
      let tls = NWProtocolTLS.Options()
      let opts = tls.securityProtocolOptions
      sec_protocol_options_set_local_identity(opts, local)
      sec_protocol_options_set_min_tls_protocol_version(opts, .TLSv12)
      let current = generation
      sec_protocol_options_set_verify_block(
        opts,
        { [weak self] _, trust, complete in
          let trustObject = sec_trust_copy_ref(trust).takeRetainedValue()
          guard let self, self.generation == current,
            let chain = SecTrustCopyCertificateChain(trustObject) as? [SecCertificate],
            let leaf = chain.first, let key = Self.publicBytes(leaf)
          else {
            complete(false)
            return
          }
          self.serverKey = key
          let accept = pin.map { $0 == self.fingerprint } ?? (self.mode == .pairing)
          complete(accept)
          if !accept { self.stop("The TV identity changed. Check the address and pair again.") }
        }, .main)
      let tcp = NWProtocolTCP.Options()
      tcp.noDelay = true
      let parameters = NWParameters(tls: tls, tcp: tcp)
      parameters.prohibitedInterfaceTypes = [.cellular]
      let conn = NWConnection(
        host: NWEndpoint.Host(ip), port: pin == nil ? 6467 : 6466, using: parameters)
      channel = conn
      conn.stateUpdateHandler = { [weak self, weak conn] state in
        MainActor.assumeIsolated {
          guard let self, let conn, self.channel === conn else { return }
          switch state {
          case .ready:
            if self.mode == .pairing { self.send(TVMessages.request) }
            self.receive(conn)
          case .failed(_), .cancelled:
            self.stop(self.retry)
          default: break
          }
        }
      }
      timeout(12)
      conn.start(queue: .main)
    } catch { stop("Couldn’t create the iPhone’s Google TV identity.") }
  }
  private func send(_ packet: Data, done: (() -> Void)? = nil) {
    guard let conn = channel else {
      stop(retry)
      return
    }
    conn.send(
      content: TVMessages.frame(packet),
      completion: .contentProcessed { [weak self, weak conn] err in
        MainActor.assumeIsolated {
          guard let self, let conn, self.channel === conn else { return }
          if err != nil { self.stop(self.retry) } else { done?() }
        }
      })
  }
  private func receive(_ conn: NWConnection) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self, weak conn] data, _, eof, err in
      MainActor.assumeIsolated {
        guard let self, let conn, self.channel === conn else { return }
        do {
          if let data { self.inbox.append(data) }
          while self.channel === conn, let packet = try TVMessages.takeFrame(&self.inbox) {
            try self.didRead(packet)
          }
          if self.channel !== conn { return }
          if eof || err != nil { self.stop(self.retry) } else { self.receive(conn) }
        } catch { self.stop("Unexpected response. Check that this is a Google TV.") }
      }
    }
  }
  private func didRead(_ packet: Data) throws {
    let f = try TVMessages.fields(packet)
    switch mode {
    case .pairing, .confirming, .waiting:
      guard TVMessages.number(f[2]) == 200 else {
        stop("The TV declined pairing. Request a fresh code.")
        return
      }
      if f[11] != nil && mode == .pairing {
        send(TVMessages.options)
      } else if f[20] != nil && mode == .pairing {
        send(TVMessages.configuration)
      } else if f[31] != nil && mode == .pairing {
        mode = .waiting
        finish(true)
        timeout(120)
      } else if f[41] != nil && mode == .confirming, let callback = pending {
        let pin = fingerprint
        pending = nil
        open(host, pin: pin, key: nil, reply: callback)
      }
    case .connecting, .ready:
      if let cfg = f[1] {
        let config = try TVMessages.fields(cfg)
        features = TVMessages.number(config[1]) & 99
        guard features & 2 != 0 else {
          stop("This TV does not support remote keys.")
          return
        }
        if let raw = config[2], let model = try TVMessages.fields(raw)[1],
          let s = String(data: model, encoding: .utf8), !s.isEmpty
        {
          deviceName = String(s.prefix(50))
        }
        send(TVMessages.configure(features))
      }
      if f[2] != nil { send(TVMessages.active(features)) }
      if let v = f[8] { send(TVMessages.pong(TVMessages.number(try TVMessages.fields(v)[1]))) }
      if f[3] != nil {
        stop("The TV rejected this command.")
        return
      }
      if f[40] != nil && mode == .connecting && features & 2 != 0 {
        mode = .ready
        respond()
      }
    default: break
    }
  }
  private func respond() {
    guard let key = nextKey else {
      finish(["model": deviceName, "fingerprint": fingerprint])
      return
    }
    nextKey = nil
    do {
      let packet = try TVMessages.key(key)
      timeout(6)
      send(packet) { [weak self] in self?.finish(true) }
    } catch { stop("That button is unavailable on Google TV.") }
  }
  deinit { channel?.cancel() }
}
