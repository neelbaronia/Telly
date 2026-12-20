import Foundation
import Security

/// One client identity for both the Google TV pairing and remote connections.
enum TVIdentity {
    private static let label = "Telly Google TV client"
    private static let lock = NSLock()

    static func loadOrCreate() throws -> SecIdentity {
        try lock.withLock {
            if let identity = try load() { return identity }
            // Recover from interruption between storing the key and certificate.
            try removeItems()
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 2048,
                kSecPrivateKeyAttrs as String: [
                    kSecAttrIsPermanent as String: true,
                    kSecAttrLabel as String: label,
                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                ] as [String: Any]
            ]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else {
                throw Failure.keychain
            }
            do {
                let item: [String: Any] = [
                    kSecValueRef as String: try certificate(for: key),
                    kSecAttrLabel as String: label,
                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                ]
                guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess,
                      let identity = try load() else { throw Failure.keychain }
                return identity
            } catch {
                try? removeItems()
                throw error
            }
        }
    }

    static func forget() throws {
        try lock.withLock { try removeItems() }
    }

    private static func load() throws -> SecIdentity? {
        // Keychain joins the certificate to the private key by public key hash.
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let result, CFGetTypeID(result) == SecIdentityGetTypeID()
        else { throw Failure.keychain }
        return (result as! SecIdentity)
    }

    private static func removeItems() throws {
        for itemClass in [kSecClassKey, kSecClassCertificate] {
            let query: [String: Any] = [
                kSecClass as String: itemClass,
                kSecAttrLabel as String: label
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Failure.keychain
            }
        }
    }

    private enum Failure: LocalizedError {
        case keychain, certificate

        var errorDescription: String? {
            switch self {
            case .keychain: return "Could not access the Google TV identity in Keychain."
            case .certificate: return "Could not create the Google TV client certificate."
            }
        }
    }

    // Security exports the RSA public key as PKCS #1. Wrap it in an X.509 v3
    // end-entity certificate, signing the encoded TBSCertificate with the key.
    private static func certificate(for key: SecKey) throws -> SecCertificate {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let rsa = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?
        else { throw Failure.certificate }

        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess
        else { throw Failure.certificate }
        serial[0] = (serial[0] & 0x7f) | 0x40 // Positive, with no redundant leading zero.

        let name = sequence(der(0x31, sequence(oid([0x55, 4, 3]), der(0x0c, Data("Telly".utf8)))))
        let now = Date()
        let validity = sequence(time(now.addingTimeInterval(-86_400)),
                                time(now.addingTimeInterval(3650 * 86_400)))
        let rsaEncryption = rsaAlgorithm(1)
        let sha256WithRSA = rsaAlgorithm(11)
        let publicKeyInfo = sequence(rsaEncryption, der(0x03, Data([0]) + rsa))
        let critical = Data([0x01, 0x01, 0xff])
        let basicConstraints = sequence(oid([0x55, 29, 19]), critical, der(0x04, sequence()))
        let digitalSignature = sequence(oid([0x55, 29, 15]), critical,
                                        der(0x04, der(0x03, Data([7, 0x80]))))
        let clientAuth = oid([0x2b, 6, 1, 5, 5, 7, 3, 2])
        let extendedUsage = sequence(oid([0x55, 29, 37]), der(0x04, sequence(clientAuth)))
        let tbs = sequence(
            der(0xa0, der(0x02, Data([2]))), der(0x02, Data(serial)), sha256WithRSA,
            name, validity, name, publicKeyInfo,
            der(0xa3, sequence(basicConstraints, digitalSignature, extendedUsage))
        )
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                                    tbs as CFData, nil) as Data?
        else { throw Failure.certificate }
        let encoded = sequence(tbs, sha256WithRSA, der(0x03, Data([0]) + signature))
        guard let certificate = SecCertificateCreateWithData(nil, encoded as CFData)
        else { throw Failure.certificate }
        return certificate
    }

    private static func time(_ date: Date) -> Data {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMddHHmmss'Z'"
        let stamp = format.string(from: date)
        if stamp.prefix(4) < "2050" { return der(0x17, Data(stamp.dropFirst(2).utf8)) }
        return der(0x18, Data(stamp.utf8))
    }

    private static func rsaAlgorithm(_ suffix: UInt8) -> Data {
        // 1.2.840.113549.1.1.n with NULL parameters.
        sequence(oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, suffix]), Data([5, 0]))
    }

    private static func oid(_ bytes: [UInt8]) -> Data { der(0x06, Data(bytes)) }

    private static func sequence(_ elements: Data...) -> Data {
        der(0x30, elements.reduce(into: Data()) { $0.append($1) })
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length = content.count
        if length < 128 { return Data([tag, UInt8(length)]) + content }
        var bytes: [UInt8] = []
        while length > 0 {
            bytes.insert(UInt8(truncatingIfNeeded: length), at: 0)
            length >>= 8
        }
        return Data([tag, 0x80 | UInt8(bytes.count)] + bytes) + content
    }
}
