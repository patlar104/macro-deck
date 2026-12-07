import Crypto
import Foundation
import Network
import SwiftASN1
import X509

public enum X509CertificateBuilderError: Error, LocalizedError {
    case invalidIPAddress(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIPAddress(let value):
            return "Invalid IPv4 or IPv6 address for SubjectAlternativeNames: \(value)"
        }
    }
}

/// RFC 5280 self-signed X.509 v3 certificate builder backed by Apple's `X509` (`swift-certificates`)
/// and `Crypto` (`swift-crypto`), avoiding manual ASN.1/DER encoding and Keychain prompts.
public enum X509CertificateBuilder {
    /// Builds and DER-serializes a self-signed X.509 v3 certificate for an ECDSA P-256 key.
    public static func buildSelfSignedCertificate(
        privateKey: P256.Signing.PrivateKey,
        commonName: String,
        dnsNames: [String] = ["localhost"],
        ipAddresses: [String] = ["127.0.0.1"],
        validForDays: Int = 1825,
        now: Date = Date()
    ) throws -> Data {
        let certificate = try buildSelfSignedX509Certificate(
            privateKey: privateKey,
            commonName: commonName,
            dnsNames: dnsNames,
            ipAddresses: ipAddresses,
            validForDays: validForDays,
            now: now
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }

    /// Builds a self-signed `X509.Certificate` using strict RFC 5280 extensions and `.ecdsaWithSHA256`.
    public static func buildSelfSignedX509Certificate(
        privateKey: P256.Signing.PrivateKey,
        commonName: String,
        dnsNames: [String] = ["localhost"],
        ipAddresses: [String] = ["127.0.0.1"],
        validForDays: Int = 1825,
        now: Date = Date()
    ) throws -> Certificate {
        let name = try DistinguishedName {
            CommonName(commonName)
        }

        // Round down to whole seconds so immediate TLS handshakes do not fail on sub-second ASN.1 skew.
        let notValidBefore = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let notValidAfter = notValidBefore.addingTimeInterval(TimeInterval(validForDays) * 86_400)

        var sanEntries: [GeneralName] = dnsNames.map { .dnsName($0) }
        for ip in ipAddresses {
            let ipBytes = try encodeIPAddressBytes(ip)
            sanEntries.append(.ipAddress(ASN1OctetString(contentBytes: ipBytes[...])))
        }

        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.notCertificateAuthority)
            Critical(KeyUsage(digitalSignature: true))
            try ExtendedKeyUsage([.serverAuth])
            SubjectAlternativeNames(sanEntries)
        }

        let issuerKey = Certificate.PrivateKey(privateKey)
        return try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: issuerKey.publicKey,
            notValidBefore: notValidBefore,
            notValidAfter: notValidAfter,
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: issuerKey
        )
    }

    /// Serializes a `Certificate` to PEM format.
    public static func pemRepresentation(of certificate: Certificate) throws -> String {
        try certificate.serializeAsPEM().pemString
    }

    public static func sha256FingerprintHex(of certDER: Data) -> String {
        let digest = SHA256.hash(data: certDER)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func encodeIPAddressBytes(_ ip: String) throws -> [UInt8] {
        if let ipv4 = IPv4Address(ip) {
            return Array(ipv4.rawValue)
        }
        if let ipv6 = IPv6Address(ip) {
            return Array(ipv6.rawValue)
        }
        throw X509CertificateBuilderError.invalidIPAddress(ip)
    }
}
