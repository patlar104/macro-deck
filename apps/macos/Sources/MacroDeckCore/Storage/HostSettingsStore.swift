import Foundation
import os

public struct HostSettings: Codable, Sendable, Equatable {
    public var allowShellCommands: Bool

    public init(allowShellCommands: Bool = false) {
        self.allowShellCommands = allowShellCommands
    }

    private enum CodingKeys: String, CodingKey {
        case allowShellCommands
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.allowShellCommands = (try? container.decodeIfPresent(Bool.self, forKey: .allowShellCommands)) ?? false
    }
}

/// Thread-safe persistence store for `HostSettings` in `host-settings.json`
/// inside the environment-scoped `storageDirectory` (keeps Production, Debug, and tests isolated).
public final class HostSettingsStore: Sendable {
    public let storageDirectory: URL
    public let fileURL: URL

    private let lock = OSAllocatedUnfairLock()

    public init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.fileURL = storageDirectory.appendingPathComponent("host-settings.json", isDirectory: false)
    }

    public func load() -> HostSettings {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode(HostSettings.self, from: data) else {
                return HostSettings()
            }
            return decoded
        }
    }

    public func save(_ settings: HostSettings) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: fileURL, options: .atomic)
        }
    }
}
