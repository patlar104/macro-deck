import Foundation

/// Thread-safe persistence store for `WatcherConfiguration` stored in `watcher-config.json`
/// inside an explicit `storageDirectory` so tests remain isolated from user Application Support.
public final class WatcherConfigStore: @unchecked Sendable {
    public let storageDirectory: URL
    public let fileURL: URL

    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    public init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.fileURL = storageDirectory.appendingPathComponent("watcher-config.json", isDirectory: false)
    }

    public func load() -> WatcherConfiguration {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let decoded = try? decoder.decode(WatcherConfiguration.self, from: data) else {
                return WatcherConfiguration()
            }
            return decoded
        }
    }

    public func save(_ configuration: WatcherConfiguration) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let data = try encoder.encode(configuration)
            try data.write(to: fileURL, options: .atomic)
        }
    }
}
