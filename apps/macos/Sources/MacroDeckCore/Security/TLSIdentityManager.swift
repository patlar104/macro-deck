import CryptoKit
import Foundation
import Security

public enum TLSIdentityError: Error, LocalizedError {
    case failedToCreateSecCertificate
    case failedToCreateSecKey(String)
    case failedToCreateSecIdentity
    case failedToBridgeNWIdentity

    public var errorDescription: String? {
        switch self {
        case .failedToCreateSecCertificate:
            return "Failed to parse generated DER certificate into SecCertificate."
        case .failedToCreateSecKey(let msg):
            return "Failed to create SecKey from P-256 private key: \(msg)"
        case .failedToCreateSecIdentity:
            return "Failed to create in-memory SecIdentity from certificate and private key."
        case .failedToBridgeNWIdentity:
            return "Failed to bridge SecIdentity to sec_identity_t."
        }
    }
}

/// Persists a stable hostId and self-signed ECDSA P-256 TLS certificate on disk,
/// and constructs an in-memory `SecIdentity` via `SecIdentityCreate` with zero Keychain
/// access and zero interactive password prompts on unsigned builds or `swift test`.
public final class TLSIdentityManager: @unchecked Sendable {
    public let hostId: UUID
    public let certificateDER: Data
    public let fingerprintHex: String
    public let secCertificate: SecCertificate
    public let secIdentity: SecIdentity

    public static func loadOrCreate(
        in storageDirectory: URL,
        hostName: String = Host.current().localizedName ?? "MacroDeckHost"
    ) throws -> TLSIdentityManager {
        let fm = FileManager.default
        try fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)

        let hostIdURL = storageDirectory.appendingPathComponent("host-id.txt")
        let keyURL = storageDirectory.appendingPathComponent("tls-key.x963")
        let certURL = storageDirectory.appendingPathComponent("tls-cert.der")

        let hostId: UUID
        if let rawId = try? String(contentsOf: hostIdURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = UUID(uuidString: rawId) {
            hostId = parsed
        } else {
            hostId = UUID()
            try hostId.uuidString.write(to: hostIdURL, atomically: true, encoding: .utf8)
        }

        let privateKey: P256.Signing.PrivateKey
        let certDER: Data

        if fm.fileExists(atPath: keyURL.path),
           fm.fileExists(atPath: certURL.path),
           let savedKeyData = try? Data(contentsOf: keyURL),
           let savedCertData = try? Data(contentsOf: certURL),
           let loadedKey = try? P256.Signing.PrivateKey(x963Representation: savedKeyData),
           SecCertificateCreateWithData(nil, savedCertData as CFData) != nil {
            privateKey = loadedKey
            certDER = savedCertData
        } else {
            privateKey = P256.Signing.PrivateKey()
            let sanitizedDNS = hostName
                .lowercased()
                .replacingOccurrences(of: " ", with: "-")
                .filter { $0.isLetter || $0.isNumber || $0 == "-" }
            var dnsNames = ["localhost"]
            if !sanitizedDNS.isEmpty {
                dnsNames.append("\(sanitizedDNS).local")
            }
            certDER = try X509CertificateBuilder.buildSelfSignedCertificate(
                privateKey: privateKey,
                commonName: "MacroDeck-\(hostId.uuidString.prefix(8))",
                dnsNames: dnsNames
            )
            try privateKey.x963Representation.write(to: keyURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            try certDER.write(to: certURL, options: .atomic)
        }

        return try TLSIdentityManager(hostId: hostId, privateKey: privateKey, certificateDER: certDER)
    }

    private init(hostId: UUID, privateKey: P256.Signing.PrivateKey, certificateDER: Data) throws {
        self.hostId = hostId
        self.certificateDER = certificateDER
        self.fingerprintHex = X509CertificateBuilder.sha256FingerprintHex(of: certificateDER)

        guard let cert = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw TLSIdentityError.failedToCreateSecCertificate
        }
        self.secCertificate = cert

        // Build in-memory SecKey from P-256 x963 representation (0x04 || X || Y || d)
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256
        ]
        var cfError: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(
            privateKey.x963Representation as CFData,
            keyAttrs as CFDictionary,
            &cfError
        ) else {
            let reason = cfError?.takeRetainedValue().localizedDescription ?? "unknown"
            throw TLSIdentityError.failedToCreateSecKey(reason)
        }

        // Pure in-memory SecIdentity — zero Keychain writes, zero ACL prompts on recompile.
        guard let identity = SecIdentityCreate(nil, cert, secKey) else {
            throw TLSIdentityError.failedToCreateSecIdentity
        }
        self.secIdentity = identity
    }

    public func makeNWIdentity() throws -> sec_identity_t {
        guard let nwIdentity = sec_identity_create(secIdentity) else {
            throw TLSIdentityError.failedToBridgeNWIdentity
        }
        return nwIdentity
    }
}
