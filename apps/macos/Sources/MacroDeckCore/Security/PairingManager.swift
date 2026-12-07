import Foundation
import Security

public struct PairedDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String { clientId }
    public var clientId: String
    public var deviceName: String
    public var platform: ClientPlatform
    public var deviceToken: String
    public var pairedAt: Date
    public var lastSeenAt: Date

    private enum CodingKeys: String, CodingKey {
        case clientId, deviceName, platform, deviceToken, pairedAt, lastSeenAt
    }

    public init(
        clientId: String,
        deviceName: String,
        platform: ClientPlatform,
        deviceToken: String,
        pairedAt: Date = Date(),
        lastSeenAt: Date = Date()
    ) {
        self.clientId = clientId
        self.deviceName = deviceName
        self.platform = platform
        self.deviceToken = deviceToken
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = try container.decode(String.self, forKey: .clientId)
        let decodedToken = try container.decode(String.self, forKey: .deviceToken)
        guard !decodedId.isEmpty, !decodedToken.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .clientId,
                in: container,
                debugDescription: "PairedDevice clientId and deviceToken must not be empty"
            )
        }
        self.clientId = decodedId
        self.deviceName = (try? container.decodeIfPresent(String.self, forKey: .deviceName)) ?? "Macro Deck Client"
        self.platform = (try? container.decodeIfPresent(ClientPlatform.self, forKey: .platform)) ?? .other
        self.deviceToken = decodedToken
        self.pairedAt = (try? container.decodeIfPresent(Date.self, forKey: .pairedAt)) ?? Date()
        self.lastSeenAt = (try? container.decodeIfPresent(Date.self, forKey: .lastSeenAt)) ?? self.pairedAt
    }
}

public struct ActivePairingCode: Sendable, Equatable {
    public let code: String
    public let expiresAt: Date

    public init(code: String, expiresAt: Date) {
        self.code = code
        self.expiresAt = expiresAt
    }
}

public enum PairingResult: Sendable, Equatable {
    case paired(PairedDevice)
    case error(AuthErrorCode, String)
}

/// Manages short-lived one-time pairing codes and persisted per-device tokens.
public actor PairingManager {
    private let storageURL: URL
    private var devices: [String: PairedDevice] = [:]
    private var activeCode: ActivePairingCode?
    private let nowProvider: @Sendable () -> Date

    public init(
        storageDirectory: URL,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storageURL = storageDirectory.appendingPathComponent("paired-devices.json")
        self.nowProvider = nowProvider
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode(LossyDecodableArray<PairedDevice>.self, from: data) {
            for device in decoded.elements {
                devices[device.clientId] = device
            }
        }
    }

    public func generatePairingCode(ttlSeconds: TimeInterval = 120) -> ActivePairingCode {
        let code = Self.randomBase64URL(byteCount: 12)
        let active = ActivePairingCode(
            code: code,
            expiresAt: nowProvider().addingTimeInterval(ttlSeconds)
        )
        self.activeCode = active
        return active
    }

    public func currentPairingCode() -> ActivePairingCode? {
        guard let active = activeCode, active.expiresAt > nowProvider() else {
            return nil
        }
        return active
    }

    public func exchangePairingCode(_ msg: AuthPairMessage) -> PairingResult {
        guard let active = activeCode else {
            return .error(.invalidCode, "No active pairing session on host.")
        }
        let now = nowProvider()
        guard now <= active.expiresAt else {
            self.activeCode = nil
            return .error(.expiredCode, "Pairing code has expired. Re-open QR pairing on Mac.")
        }
        guard Self.constantTimeEquals(active.code, msg.pairingCode) else {
            return .error(.invalidCode, "Invalid pairing code.")
        }

        // Single-use code consumed
        self.activeCode = nil

        let token = Self.randomBase64URL(byteCount: 32)
        let device = PairedDevice(
            clientId: msg.clientId,
            deviceName: msg.deviceName,
            platform: msg.platform,
            deviceToken: token,
            pairedAt: now,
            lastSeenAt: now
        )
        devices[device.clientId] = device
        persist()
        return .paired(device)
    }

    public func authenticate(_ msg: AuthHelloMessage) -> PairedDevice? {
        guard var existing = devices[msg.clientId],
              Self.constantTimeEquals(existing.deviceToken, msg.deviceToken) else {
            return nil
        }
        existing.deviceName = msg.deviceName
        existing.platform = msg.platform
        existing.lastSeenAt = nowProvider()
        devices[msg.clientId] = existing
        persist()
        return existing
    }

    public func listDevices() -> [PairedDevice] {
        devices.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    public func revokeDevice(clientId: String) {
        devices.removeValue(forKey: clientId)
        persist()
    }

    public static func makePairingURI(
        hostId: UUID,
        bonjourName: String,
        hintHost: String,
        port: UInt16,
        fingerprintHex: String,
        pairingCode: String,
        protocolVersion: Int = MacroDeckProtocol.currentVersion,
        minProtocolVersion: Int = MacroDeckProtocol.minSupportedVersion,
        capabilities: [String] = MacroDeckProtocol.defaultSupportedCapabilities
    ) -> String {
        var components = URLComponents()
        components.scheme = "macrodeck"
        components.host = "pair"
        var items = [
            URLQueryItem(name: "id", value: hostId.uuidString),
            URLQueryItem(name: "bonjour", value: bonjourName),
            URLQueryItem(name: "hint", value: "\(hintHost):\(port)"),
            URLQueryItem(name: "fp", value: fingerprintHex),
            URLQueryItem(name: "code", value: pairingCode),
            URLQueryItem(name: "pv", value: "\(protocolVersion)"),
            URLQueryItem(name: "minv", value: "\(minProtocolVersion)"),
        ]
        items.append(URLQueryItem(name: "caps", value: capabilities.joined(separator: ",")))
        components.queryItems = items
        return components.string ?? ""
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Array(devices.values)) {
            try? data.write(to: storageURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        }
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }
}
