import Foundation

/// Runtime build environment separating Production and Debug macOS companion installs
/// so both `.app` bundles can run side-by-side without port, Bonjour, or storage collisions.
public enum MacroDeckEnvironment: String, Sendable, Equatable, CaseIterable {
    case production = "prod"
    case debug = "debug"

    #if DEBUG
    public static let compiledForDebug: Bool = true
    #else
    public static let compiledForDebug: Bool = false
    #endif

    public var isDebug: Bool {
        self == .debug
    }

    public var displayName: String {
        switch self {
        case .production: return "Macro Deck"
        case .debug: return "Macro Deck Debug"
        }
    }

    public var menuBarSymbolName: String {
        isDebug ? "dial.medium" : "dial.medium.fill"
    }

    public func windowTitle(_ base: String) -> String {
        isDebug ? "\(base) (Debug)" : base
    }

    public var bundleIdentifier: String {
        switch self {
        case .production: return "com.macrodeck.macos"
        case .debug: return "com.macrodeck.macos.debug"
        }
    }

    public var defaultPort: UInt16 {
        switch self {
        case .production: return 9443
        case .debug: return 9444
        }
    }

    public var storageFolderName: String {
        switch self {
        case .production: return "MacroDeck"
        case .debug: return "MacroDeck-Debug"
        }
    }

    public func bonjourHostName(baseName: String = Host.current().localizedName ?? "Macro Deck Host") -> String {
        switch self {
        case .production:
            return baseName
        case .debug:
            return "\(baseName) (Debug)"
        }
    }

    public func storageDirectory(appSupportRoot: URL? = nil) -> URL {
        let base = appSupportRoot
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(storageFolderName, isDirectory: true)
    }

    /// Resolves the active environment from (in order of precedence):
    /// 1. `MACRODECK_ENV` process environment variable (`prod`/`production` or `debug`/`dev`)
    /// 2. `MacroDeckEnvironment` key in `Info.plist`
    /// 3. `.debug` suffix on `CFBundleIdentifier`
    /// 4. Swift build configuration (`#if DEBUG`)
    public static func current(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        compiledForDebug: Bool = MacroDeckEnvironment.compiledForDebug
    ) -> MacroDeckEnvironment {
        if let raw = processEnvironment["MACRODECK_ENV"] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = parse(trimmed) {
                return parsed
            }
            if !trimmed.isEmpty {
                logWarning("Ignoring invalid MACRODECK_ENV='\(trimmed)' (expected 'prod' or 'debug').")
            }
        }
        if let raw = infoDictionary?["MacroDeckEnvironment"] as? String, let parsed = parse(raw) {
            return parsed
        }
        if let bundleId = bundleIdentifier?.lowercased(), bundleId.hasSuffix(".debug") {
            return .debug
        }
        return compiledForDebug ? .debug : .production
    }

    /// Resolves the preferred WebSocket port from `MACRODECK_PORT`, `Info.plist` `MacroDeckPort`, or `defaultPort`.
    public func resolvedPort(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UInt16 {
        if let raw = processEnvironment["MACRODECK_PORT"] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = UInt16(trimmed), parsed > 0 {
                return parsed
            }
            if !trimmed.isEmpty {
                Self.logWarning("Ignoring invalid MACRODECK_PORT='\(trimmed)' (expected 1...65535); using fallback port.")
            }
        }
        if let num = infoDictionary?["MacroDeckPort"] as? NSNumber {
            let value = num.intValue
            if value > 0, value <= Int(UInt16.max) {
                return UInt16(value)
            }
        }
        if let str = infoDictionary?["MacroDeckPort"] as? String,
           let parsed = UInt16(str.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0 {
            return parsed
        }
        return defaultPort
    }

    private static func parse(_ raw: String) -> MacroDeckEnvironment? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "prod", "production", "release":
            return .production
        case "debug", "dev", "development":
            return .debug
        default:
            return nil
        }
    }

    private static func logWarning(_ message: String) {
        FileHandle.standardError.write(Data("MacroDeckEnvironment warning: \(message)\n".utf8))
    }
}
