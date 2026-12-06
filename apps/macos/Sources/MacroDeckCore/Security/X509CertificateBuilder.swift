import CryptoKit
import Foundation

/// Pure-Swift RFC 5280 self-signed X.509 v3 DER certificate builder for ECDSA P-256 keys.
/// Avoids external dependencies and shell invocations while producing certificates valid for
/// macOS Security.framework, Network.framework TLS, and Dart's X509Certificate.
public enum X509CertificateBuilder {
    public static func buildSelfSignedCertificate(
        privateKey: P256.Signing.PrivateKey,
        commonName: String,
        dnsNames: [String] = ["localhost"],
        validForDays: Int = 1825,
        now: Date = Date()
    ) throws -> Data {
        let serialBytes = randomSerialNumber()

        // AlgorithmIdentifier: ecdsa-with-SHA256 (1.2.840.10045.4.3.2)
        let ecdsaWithSha256Alg = derSequence([
            derOID([1, 2, 840, 10045, 4, 3, 2])
        ])

        // Name: CN=<commonName>
        let name = derSequence([
            derSet([
                derSequence([
                    derOID([2, 5, 4, 3]), // id-at-commonName
                    derUTF8String(commonName)
                ])
            ])
        ])

        // Validity (notBefore = now - 5 minutes for clock skew tolerance)
        let notBefore = now.addingTimeInterval(-300)
        let notAfter = now.addingTimeInterval(TimeInterval(validForDays) * 86_400)
        let validity = derSequence([
            derTime(notBefore),
            derTime(notAfter)
        ])

        // SubjectPublicKeyInfo for P-256 (id-ecPublicKey 1.2.840.10045.2.1 + prime256v1 1.2.840.10045.3.1.7)
        let pubKeyBytes = privateKey.publicKey.x963Representation
        let spki = derSequence([
            derSequence([
                derOID([1, 2, 840, 10045, 2, 1]),
                derOID([1, 2, 840, 10045, 3, 1, 7])
            ]),
            derBitString(pubKeyBytes)
        ])

        // Extensions [3] EXPLICIT SEQUENCE OF Extension
        var extensions: [Data] = []

        // BasicConstraints (2.5.29.19), critical = true, CA = false
        extensions.append(derSequence([
            derOID([2, 5, 29, 19]),
            derBoolean(true),
            derOctetString(derSequence([]))
        ]))

        // KeyUsage (2.5.29.15), critical = true, digitalSignature (bit 0 = 0x80, 7 unused bits)
        extensions.append(derSequence([
            derOID([2, 5, 29, 15]),
            derBoolean(true),
            derOctetString(derBitString(Data([0x80]), unusedBits: 7))
        ]))

        // ExtendedKeyUsage (2.5.29.37): id-kp-serverAuth (1.3.6.1.5.5.7.3.1)
        extensions.append(derSequence([
            derOID([2, 5, 29, 37]),
            derOctetString(derSequence([
                derOID([1, 3, 6, 1, 5, 5, 7, 3, 1])
            ]))
        ]))

        // SubjectAltName (2.5.29.17): dNSName [2] IMPLICIT IA5String + iPAddress [7] for 127.0.0.1
        var sanEntries: [Data] = dnsNames.map { dns in
            derTLV(tag: 0x82, value: Data(dns.utf8))
        }
        // Always include 127.0.0.1 for local loopback testing
        sanEntries.append(derTLV(tag: 0x87, value: Data([127, 0, 0, 1])))
        extensions.append(derSequence([
            derOID([2, 5, 29, 17]),
            derOctetString(derSequence(sanEntries))
        ]))

        let extensionsField = derExplicit(tagNumber: 3, inner: derSequence(extensions))

        // TBSCertificate
        let versionV3 = derExplicit(tagNumber: 0, inner: derInteger(Data([0x02])))
        let tbsCertificate = derSequence([
            versionV3,
            derInteger(serialBytes),
            ecdsaWithSha256Alg,
            name,       // issuer
            validity,
            name,       // subject (self-signed)
            spki,
            extensionsField
        ])

        let signature = try privateKey.signature(for: tbsCertificate)
        let signatureDER = signature.derRepresentation

        // Final Certificate SEQUENCE
        return derSequence([
            tbsCertificate,
            ecdsaWithSha256Alg,
            derBitString(signatureDER)
        ])
    }

    public static func sha256FingerprintHex(of certDER: Data) -> String {
        let digest = SHA256.hash(data: certDER)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - ASN.1 DER Primitives

    private static func randomSerialNumber() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        // Ensure positive non-zero ASN.1 INTEGER with MSB clear and high bit set to avoid leading zero stripping
        bytes[0] = (bytes[0] & 0x7F) | 0x01
        return Data(bytes)
    }

    private static func derTLV(tag: UInt8, value: Data) -> Data {
        var out = Data([tag])
        out.append(derLength(value.count))
        out.append(value)
        return out
    }

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var len = length
        var bytes: [UInt8] = []
        while len > 0 {
            bytes.insert(UInt8(len & 0xFF), at: 0)
            len >>= 8
        }
        var out = Data([0x80 | UInt8(bytes.count)])
        out.append(contentsOf: bytes)
        return out
    }

    private static func derSequence(_ elements: [Data]) -> Data {
        var body = Data()
        for el in elements { body.append(el) }
        return derTLV(tag: 0x30, value: body)
    }

    private static func derSet(_ elements: [Data]) -> Data {
        var body = Data()
        for el in elements { body.append(el) }
        return derTLV(tag: 0x31, value: body)
    }

    private static func derExplicit(tagNumber: UInt8, inner: Data) -> Data {
        return derTLV(tag: 0xA0 | tagNumber, value: inner)
    }

    private static func derBoolean(_ value: Bool) -> Data {
        return derTLV(tag: 0x01, value: Data([value ? 0xFF : 0x00]))
    }

    private static func derInteger(_ rawPositiveBytes: Data) -> Data {
        var bytes = rawPositiveBytes
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return derTLV(tag: 0x02, value: bytes)
    }

    private static func derBitString(_ data: Data, unusedBits: UInt8 = 0) -> Data {
        var value = Data([unusedBits])
        value.append(data)
        return derTLV(tag: 0x03, value: value)
    }

    private static func derOctetString(_ data: Data) -> Data {
        return derTLV(tag: 0x04, value: data)
    }

    private static func derUTF8String(_ string: String) -> Data {
        return derTLV(tag: 0x0C, value: Data(string.utf8))
    }

    private static func derOID(_ components: [UInt64]) -> Data {
        precondition(components.count >= 2)
        var encoded = Data([UInt8(components[0] * 40 + components[1])])
        for value in components.dropFirst(2) {
            if value == 0 {
                encoded.append(0x00)
            } else {
                var v = value
                var chunks: [UInt8] = []
                while v > 0 {
                    chunks.insert(UInt8(v & 0x7F), at: 0)
                    v >>= 7
                }
                for i in 0..<(chunks.count - 1) {
                    chunks[i] |= 0x80
                }
                encoded.append(contentsOf: chunks)
            }
        }
        return derTLV(tag: 0x06, value: encoded)
    }

    private static func derTime(_ date: Date) -> Data {
        let cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        let year = cal.component(.year, from: date)
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.timeZone = utc
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if year >= 1950 && year < 2050 {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
            return derTLV(tag: 0x17, value: Data(formatter.string(from: date).utf8)) // UTCTime
        } else {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            return derTLV(tag: 0x18, value: Data(formatter.string(from: date).utf8)) // GeneralizedTime
        }
    }
}
