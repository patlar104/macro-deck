import CryptoKit
import Foundation

/// Persists DeckProfiles as human-readable JSON files in a directory, seeds defaults if empty,
/// and watches for external edits via `DispatchSource` with a SHA-256 content-hash guard so
/// writes from the Visual Deck Editor never cause redundant reload/re-sync loops.
public final class ProfileStore: @unchecked Sendable {
    public let profilesDirectory: URL
    public var onExternalReload: (@Sendable ([DeckProfile]) -> Void)?

    private let lock = NSLock()
    private var profilesById: [String: DeckProfile] = [:]
    private var knownHashesByFilename: [String: String] = [:]
    private var dirFD: Int32 = -1
    private var watchSource: DispatchSourceFileSystemObject?
    private let watchQueue = DispatchQueue(label: "com.macrodeck.profilestore.watch")

    public init(profilesDirectory: URL, seedFixturesDirectory: URL? = nil) throws {
        self.profilesDirectory = profilesDirectory
        try FileManager.default.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)

        try seedIfNeeded(from: seedFixturesDirectory)
        try reloadAllFromDisk(notifyIfExternal: false)
    }

    deinit {
        stopWatching()
    }

    public func allProfiles() -> [DeckProfile] {
        lock.withLock {
            profilesById.values.sorted { lhs, rhs in
                if lhs.isDefault == true && rhs.isDefault != true { return true }
                if rhs.isDefault == true && lhs.isDefault != true { return false }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public func profile(id: String) -> DeckProfile? {
        lock.withLock { profilesById[id] }
    }

    public func requiresWindowTitleWatching(for bundleId: String) -> Bool {
        lock.withLock {
            profilesById.values.contains { profile in
                guard let rules = profile.matchRules else { return false }
                return rules.bundleIds.contains(bundleId) && !(rules.windowTitleRegex?.isEmpty ?? true)
            }
        }
    }

    /// Saves a profile atomically and records its SHA-256 hash *before* returning so the
    /// directory file-watcher ignores this self-initiated write.
    public func save(_ profile: DeckProfile) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        let hash = Self.sha256Hex(data)
        let filename = "\(Self.sanitizedFilename(profile.id)).json"
        let fileURL = profilesDirectory.appendingPathComponent(filename)

        lock.withLock {
            knownHashesByFilename[filename] = hash
            profilesById[profile.id] = profile
        }

        try data.write(to: fileURL, options: .atomic)
    }

    public func delete(profileId: String) throws {
        let filename = "\(Self.sanitizedFilename(profileId)).json"
        let fileURL = profilesDirectory.appendingPathComponent(filename)
        lock.withLock {
            knownHashesByFilename.removeValue(forKey: filename)
            profilesById.removeValue(forKey: profileId)
        }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    public func startWatching() {
        stopWatching()
        let fd = open(profilesDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: watchQueue
        )
        source.setEventHandler { [weak self] in
            self?.handleDirectoryEvent()
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        watchSource = source
        source.resume()
    }

    public func stopWatching() {
        watchSource?.cancel()
        watchSource = nil
        dirFD = -1
    }

    private func handleDirectoryEvent() {
        _ = try? reloadAllFromDisk(notifyIfExternal: true)
    }

    @discardableResult
    public func reloadAllFromDisk(notifyIfExternal: Bool) throws -> Bool {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: profilesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        let jsonURLs = urls.filter { $0.pathExtension.lowercased() == "json" }
        var diskHashes: [String: String] = [:]
        var decodedProfiles: [String: DeckProfile] = [:]
        let decoder = JSONDecoder()

        for url in jsonURLs {
            guard let data = try? Data(contentsOf: url) else { continue }
            let hash = Self.sha256Hex(data)
            diskHashes[url.lastPathComponent] = hash
            if let profile = try? decoder.decode(DeckProfile.self, from: data) {
                decodedProfiles[profile.id] = profile
            }
        }

        let changedExternally: Bool = lock.withLock {
            let isDifferent = (diskHashes != knownHashesByFilename)
            if isDifferent || profilesById.isEmpty {
                knownHashesByFilename = diskHashes
                profilesById = decodedProfiles
            }
            return isDifferent
        }

        if notifyIfExternal && changedExternally {
            let snapshot = allProfiles()
            onExternalReload?(snapshot)
        }
        return changedExternally
    }

    private func seedIfNeeded(from fixturesDir: URL?) throws {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "json" } ?? []
        guard existing.isEmpty else { return }

        if let fixturesDir, fm.fileExists(atPath: fixturesDir.path),
           let fixtureFiles = try? fm.contentsOfDirectory(at: fixturesDir, includingPropertiesForKeys: nil) {
            let jsonFixtures = fixtureFiles.filter { $0.pathExtension.lowercased() == "json" }
            if !jsonFixtures.isEmpty {
                for src in jsonFixtures {
                    let dst = profilesDirectory.appendingPathComponent(src.lastPathComponent)
                    try? fm.copyItem(at: src, to: dst)
                }
                return
            }
        }

        // Embedded fallback default profile if fixtures directory isn't bundled/provided
        try save(Self.embeddedDefaultProfile())
    }

    public static func embeddedDefaultProfile() -> DeckProfile {
        DeckProfile(
            id: "default-desktop",
            name: "Desktop Core",
            icon: "desktopcomputer",
            isDefault: true,
            matchRules: MatchRules(bundleIds: [], priority: 0),
            grid: DeckGridSpec(columns: 4, rows: 6, orientation: .portrait),
            widgets: [
                DeckWidget(
                    id: "btn-spotlight",
                    type: .button,
                    col: 0, row: 0, colSpan: 2, rowSpan: 1,
                    style: WidgetStyle(label: "SPOTLIGHT", sublabel: "⌘ SPACE", icon: "magnifyingglass", accentColor: "#F59E0B", material: .anodized),
                    haptic: HapticSpec(profile: .mechanicalClick, intensity: 0.9),
                    bindings: ["press": DeckAction(type: .hotkey, key: "space", modifiers: [.cmd])]
                ),
                DeckWidget(
                    id: "btn-mod-shift",
                    type: .button,
                    col: 0, row: 1, colSpan: 1, rowSpan: 1,
                    style: WidgetStyle(label: "SHIFT", sublabel: "HOLD", icon: "shift", accentColor: "#A78BFA", material: .matte),
                    haptic: HapticSpec(profile: .mechanicalClick, intensity: 0.8),
                    config: WidgetConfig(holdable: true),
                    bindings: ["press": DeckAction(type: .modifierHold, modifiers: [.shift])]
                ),
                DeckWidget(
                    id: "dial-tab-nav",
                    type: .rotaryDial,
                    col: 0, row: 2, colSpan: 2, rowSpan: 2,
                    style: WidgetStyle(label: "TABS / MUTE", sublabel: "TURN • CLICK", icon: "dial.medium", accentColor: "#F59E0B", material: .anodized),
                    haptic: HapticSpec(profile: .heavyDetent, intensity: 0.9),
                    config: WidgetConfig(detentsPerRevolution: 24, hasCenterButton: true, continuous: false),
                    bindings: [
                        "turnCW": DeckAction(type: .hotkey, key: "]", modifiers: [.cmd, .shift]),
                        "turnCCW": DeckAction(type: .hotkey, key: "[", modifiers: [.cmd, .shift]),
                        "centerPress": DeckAction(type: .systemVolume, volumeMode: .toggleMute)
                    ]
                ),
                DeckWidget(
                    id: "slider-master-vol",
                    type: .slider,
                    col: 2, row: 2, colSpan: 1, rowSpan: 4,
                    style: WidgetStyle(label: "VOLUME", sublabel: "SYS OUT", icon: "speaker.wave.2", accentColor: "#10B981", material: .anodized),
                    haptic: HapticSpec(profile: .rubberFader, intensity: 0.85),
                    config: WidgetConfig(orientation: .vertical, min: 0.0, max: 1.0, stepCount: 20, centerDetent: false, stateSource: "system.volume"),
                    bindings: ["valueChange": DeckAction(type: .systemVolume, volumeMode: .set)]
                ),
                DeckWidget(
                    id: "btn-play-pause",
                    type: .button,
                    col: 3, row: 2, colSpan: 1, rowSpan: 2,
                    style: WidgetStyle(label: "PLAY", sublabel: "MEDIA", icon: "playpause.fill", accentColor: "#F59E0B", material: .matte),
                    haptic: HapticSpec(profile: .mechanicalClick, intensity: 0.95),
                    bindings: ["press": DeckAction(type: .mediaKey, mediaKey: .playPause)]
                )
            ]
        )
    }

    private static func sanitizedFilename(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }.reduce(into: "") { $0.append($1) }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
