import Foundation
import IssueReporting
import Observation

/// Central coordinator binding TLS WebSocketServer, ProfileStore, AppContextWatcher,
/// PairingManager, and ActionRouter for the macOS Companion app.
@MainActor
@Observable
public final class MacroDeckCoordinator: WebSocketServerDelegate {
    public let environment: MacroDeckEnvironment
    public let storageDirectory: URL
    public let tlsIdentity: TLSIdentityManager
    public let pairingManager: PairingManager
    public let profileStore: ProfileStore
    public let hostSettingsStore: HostSettingsStore
    public let keyCodeResolver: SauceKeyCodeResolver
    public let audioExecutor: CoreAudioExecutor
    public let watcherCoordinator: WatcherStateCoordinator
    public let actionRouter: ActionRouter
    public let server: WebSocketServer

    public private(set) var isServerRunning: Bool = false
    public private(set) var listeningPort: UInt16 = 0
    public private(set) var serverError: String?
    public private(set) var connectedClients: [ConnectedClientInfo] = []
    public private(set) var pairedDevices: [PairedDevice] = []
    public private(set) var profiles: [DeckProfile] = []
    public private(set) var activeProfile: DeckProfile?
    public private(set) var activeApp: ActiveAppInfo?
    public private(set) var pinnedProfileId: String?
    public private(set) var isAccessibilityTrusted: Bool = false
    public private(set) var watcherStatus: WatcherStatusSnapshot
    public private(set) var watcherConfig: WatcherConfiguration
    public private(set) var watcherPermissions: WatcherPermissionHealth
    public private(set) var recentActionDiagnostics: [ActionDiagnostic] = []

    public var lastActionDiagnostic: ActionDiagnostic? {
        recentActionDiagnostics.last
    }

    public var allowShellCommands: Bool {
        didSet {
            actionRouter.allowShellCommands = allowShellCommands
            guard oldValue != allowShellCommands else { return }
            do {
                try hostSettingsStore.save(HostSettings(allowShellCommands: allowShellCommands))
            } catch {
                ActionLog.actions.error("Failed to persist host-settings.json: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private let startBackgroundWatchers: Bool
    private var contextWatcher: AppContextWatcher?
    private var editorPushTask: Task<Void, Never>?
    private var isStartingServer: Bool = false

    public init(
        environment: MacroDeckEnvironment = .production,
        storageDirectory: URL? = nil,
        fixturesDirectory: URL? = nil,
        hostName: String? = nil,
        watcherCoordinator: WatcherStateCoordinator? = nil,
        startBackgroundWatchers: Bool = false
    ) throws {
        let resolvedStorage = storageDirectory ?? environment.storageDirectory()
        let resolvedFixtures = fixturesDirectory ?? MacroDeckCoordinator.locateWorkspaceFixtures()
        let resolvedHostName = hostName ?? environment.bonjourHostName()

        self.environment = environment
        self.storageDirectory = resolvedStorage
        self.startBackgroundWatchers = startBackgroundWatchers
        try FileManager.default.createDirectory(at: resolvedStorage, withIntermediateDirectories: true)

        self.tlsIdentity = try TLSIdentityManager.loadOrCreate(in: resolvedStorage)
        self.pairingManager = PairingManager(storageDirectory: resolvedStorage)
        self.profileStore = try ProfileStore(
            profilesDirectory: resolvedStorage.appendingPathComponent("profiles", isDirectory: true),
            seedFixturesDirectory: resolvedFixtures
        )
        let hostSettingsStore = HostSettingsStore(storageDirectory: resolvedStorage)
        self.hostSettingsStore = hostSettingsStore
        let loadedHostSettings = hostSettingsStore.load()

        let keyCodeResolver = SauceKeyCodeResolver()
        keyCodeResolver.refreshFromActiveLayout()
        self.keyCodeResolver = keyCodeResolver

        let hotkeyExecutor = HotkeyExecutor(keyCodeResolver: keyCodeResolver)
        let audioExecutor = CoreAudioExecutor()
        self.audioExecutor = audioExecutor

        let resolvedWatcher = watcherCoordinator ?? WatcherStateCoordinator(
            configStore: WatcherConfigStore(storageDirectory: resolvedStorage),
            hotkeyExecutor: hotkeyExecutor,
            audioController: audioExecutor
        )
        self.watcherCoordinator = resolvedWatcher
        self.watcherStatus = resolvedWatcher.currentSnapshot()
        self.watcherConfig = resolvedWatcher.currentConfiguration()
        self.watcherPermissions = resolvedWatcher.permissionHealth()

        self.actionRouter = ActionRouter(
            hotkeyExecutor: hotkeyExecutor,
            audioController: audioExecutor,
            allowShellCommands: loadedHostSettings.allowShellCommands,
            watcherHandler: resolvedWatcher,
            watcherStateProvider: resolvedWatcher
        )
        self.allowShellCommands = loadedHostSettings.allowShellCommands
        self.server = WebSocketServer(
            hostName: resolvedHostName,
            tlsIdentity: tlsIdentity,
            pairingManager: pairingManager
        )

        self.profiles = profileStore.allProfiles()
        self.activeProfile = ContextMatcher.match(activeApp: nil, profiles: self.profiles)
        self.isAccessibilityTrusted = AppContextWatcher.isAccessibilityTrusted(prompt: false)

        self.profileStore.onExternalReload = { [weak self] reloaded in
            Task { @MainActor [weak self] in
                self?.handleExternalProfileReload(reloaded)
            }
        }

        self.audioExecutor.onAudioStateChanged = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.broadcastCurrentAudioState()
            }
        }

        let forwardDiagnostic: @Sendable (ActionDiagnostic) -> Void = { [weak self] diagnostic in
            Task { @MainActor [weak self] in
                self?.recordActionDiagnostic(diagnostic)
            }
        }
        self.actionRouter.onDiagnostic = forwardDiagnostic
        self.audioExecutor.onDiagnostic = forwardDiagnostic

        resolvedWatcher.onStatusChanged = { [weak self] newSnapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.watcherStatus = newSnapshot
                self.watcherPermissions = self.watcherCoordinator.permissionHealth()
                self.broadcastWatcherState()
            }
        }

        self.contextWatcher = AppContextWatcher(
            requiresWindowTitleForBundleId: { [weak self] bundleId in
                self?.profileStore.requiresWindowTitleWatching(for: bundleId) ?? false
            },
            onChange: { [weak self] appInfo in
                self?.handleActiveAppChanged(appInfo)
            }
        )
    }

    public func start(port: UInt16 = 0) async {
        guard !isServerRunning, !isStartingServer else { return }
        isStartingServer = true
        defer { isStartingServer = false }

        await server.setDelegate(self)
        do {
            let boundPort = try await server.start(port: port, advertiseBonjour: true)
            self.listeningPort = boundPort
            self.isServerRunning = true
            self.serverError = nil
        } catch {
            self.serverError = error.localizedDescription
            self.isServerRunning = false
            return
        }

        profileStore.startWatching()
        keyCodeResolver.startObserving()
        audioExecutor.startObserving()
        contextWatcher?.start()
        if startBackgroundWatchers {
            watcherCoordinator.start()
        }
        pairedDevices = await pairingManager.listDevices()
        refreshAccessibilityStatus()
    }

    public func stop() async {
        editorPushTask?.cancel()
        contextWatcher?.stop()
        watcherCoordinator.stop()
        audioExecutor.stopObserving()
        keyCodeResolver.stopObserving()
        profileStore.stopWatching()
        actionRouter.hotkeyExecutor.releaseAllHeldKeys()
        await server.stop()
        isServerRunning = false
        listeningPort = 0
        connectedClients = []
    }

    public func refreshAccessibilityStatus(prompt: Bool = false) {
        isAccessibilityTrusted = AppContextWatcher.isAccessibilityTrusted(prompt: prompt)
        if isAccessibilityTrusted {
            contextWatcher?.refreshCurrentApplication()
        }
        refreshWatcherPermissions()
    }

    public func dispatchWatcherCommand(_ command: WatcherCommand, playbackRate: Double? = nil) {
        watcherCoordinator.dispatchWatcherCommand(command, playbackRate: playbackRate)
        watcherStatus = watcherCoordinator.currentSnapshot()
        watcherPermissions = watcherCoordinator.permissionHealth()
        broadcastWatcherState()
    }

    public func updateWatcherConfiguration(_ config: WatcherConfiguration) throws {
        try watcherCoordinator.updateConfiguration(config)
        watcherConfig = watcherCoordinator.currentConfiguration()
        watcherStatus = watcherCoordinator.currentSnapshot()
        watcherPermissions = watcherCoordinator.permissionHealth()
        broadcastWatcherState()
    }

    public func refreshWatcherPermissions() {
        watcherPermissions = watcherCoordinator.permissionHealth()
    }

    public func generatePairingPayload() async -> (uri: String, code: ActivePairingCode) {
        let activeCode = await pairingManager.generatePairingCode(ttlSeconds: 120)
        let ipHint = LANAddressResolver.primaryIPv4Address()
        let uri = PairingManager.makePairingURI(
            hostId: tlsIdentity.hostId,
            bonjourName: server.hostName,
            hintHost: ipHint,
            port: listeningPort,
            fingerprintHex: tlsIdentity.fingerprintHex,
            pairingCode: activeCode.code,
            protocolVersion: server.protocolVersion,
            minProtocolVersion: server.minProtocolVersion,
            capabilities: server.supportedCapabilities
        )
        return (uri, activeCode)
    }

    public func revokeDevice(clientId: String) async {
        await pairingManager.revokeDevice(clientId: clientId)
        await server.disconnectClient(clientId: clientId)
        pairedDevices = await pairingManager.listDevices()
        connectedClients = await server.connectedClients()
    }

    public func selectProfile(id: String, pin: Bool) {
        pinnedProfileId = pin ? id : nil
        if let profile = profiles.first(where: { $0.id == id }) {
            activateProfile(profile, reason: .manualSelect)
        }
    }

    public func unpinProfile() {
        pinnedProfileId = nil
        if let matched = ContextMatcher.match(activeApp: activeApp, profiles: profiles, pinnedProfileId: nil) {
            activateProfile(matched, reason: .contextSwitch)
        }
    }

    /// Saves edits from the Visual Deck Editor with hash-guarded echo suppression and debounced live push to connected phones.
    public func saveProfileFromEditor(_ profile: DeckProfile) throws {
        try profileStore.save(profile)
        profiles = profileStore.allProfiles()
        contextWatcher?.refreshCurrentApplication()

        if activeProfile?.id == profile.id {
            activeProfile = profile
            editorPushTask?.cancel()
            editorPushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, let self, let current = self.activeProfile else { return }
                self.broadcastProfileActivation(current, reason: .profileEdited)
            }
        }
    }

    public func deleteProfile(id: String) throws {
        try profileStore.delete(profileId: id)
        profiles = profileStore.allProfiles()
        if pinnedProfileId == id { pinnedProfileId = nil }
        if activeProfile?.id == id,
           let fallback = ContextMatcher.match(activeApp: activeApp, profiles: profiles, pinnedProfileId: pinnedProfileId) {
            activateProfile(fallback, reason: .profileEdited)
        }
    }

    public func sendHapticPreview(profile: HapticProfile, intensity: Double = 0.9) {
        Task {
            await server.broadcast { client in
                guard client.negotiatedCapabilities.contains("haptic_preview") else {
                    return nil as HapticPreviewMessage?
                }
                return HapticPreviewMessage(
                    v: client.negotiatedProtocolVersion,
                    profile: profile,
                    intensity: intensity
                )
            }
        }
    }

    // MARK: - WebSocketServerDelegate

    public nonisolated func server(_ server: WebSocketServer, didAuthenticateClient client: ConnectedClientInfo) async {
        let clients = await server.connectedClients()
        let paired = await pairingManager.listDevices()
        let snapshot: (profile: DeckProfile, activeApp: ActiveAppInfo?, availableProfiles: [ProfileSummary], initialState: [String: WidgetState])? = await MainActor.run {
            self.connectedClients = clients
            self.pairedDevices = paired
            guard let profile = self.activeProfile else { return nil }
            return (
                profile: profile.clientSanitized(),
                activeApp: self.activeApp,
                availableProfiles: self.profiles.map { $0.summary() },
                initialState: self.actionRouter.currentInitialState(for: profile)
            )
        }
        if let snapshot {
            await server.send(toClientId: client.id) { targetClient in
                Self.tailorActivateMessage(
                    for: targetClient,
                    reason: .initialSync,
                    sanitizedProfile: snapshot.profile,
                    activeApp: snapshot.activeApp,
                    availableProfiles: snapshot.availableProfiles,
                    initialState: snapshot.initialState
                )
            }
        }
    }

    public nonisolated func server(_ server: WebSocketServer, didDisconnectClientId clientId: String) async {
        // Safety invariant: always release any held modifier keys on client disconnect or heartbeat timeout
        let clients = await server.connectedClients()
        await MainActor.run {
            self.actionRouter.hotkeyExecutor.releaseAllHeldKeys(for: clientId)
            self.connectedClients = clients
        }
    }

    public nonisolated func server(_ server: WebSocketServer, didReceiveControlEvent event: ControlEventMessage, from clientId: String) async {
        await MainActor.run {
            guard let profile = self.activeProfile else { return }
            let result = self.actionRouter.handle(event: event, in: profile, clientId: clientId)
            if !result.stateUpdates.isEmpty {
                let updates = result.stateUpdates
                Task {
                    await server.broadcast { client in
                        guard client.negotiatedCapabilities.contains("live_feedback") else {
                            return nil as StatePatchMessage?
                        }
                        return StatePatchMessage(v: client.negotiatedProtocolVersion, updates: updates)
                    }
                }
            }
            if let nextProfileId = result.switchToProfileId {
                if let target = self.profiles.first(where: { $0.id == nextProfileId }) {
                    self.activateProfile(target, reason: .manualSelect)
                } else {
                    ActionLog.actions.warning("Profile switch target '\(nextProfileId, privacy: .public)' not found for widgetId='\(event.widgetId, privacy: .public)'")
                    self.recordActionDiagnostic(ActionDiagnostic(
                        severity: .warning,
                        code: .profileNotFound,
                        message: "Profile '\(nextProfileId)' could not be found.",
                        widgetId: event.widgetId
                    ))
                }
            }
        }
    }

    public nonisolated func server(_ server: WebSocketServer, didSelectProfile request: ProfileSelectMessage, from clientId: String) async {
        await MainActor.run {
            self.selectProfile(id: request.profileId, pin: request.pin ?? false)
        }
    }

    // MARK: - Internal Coordination

    private func handleActiveAppChanged(_ appInfo: ActiveAppInfo) {
        activeApp = appInfo
        guard let matched = ContextMatcher.match(activeApp: appInfo, profiles: profiles, pinnedProfileId: pinnedProfileId) else {
            return
        }
        if matched.id != activeProfile?.id {
            activateProfile(matched, reason: .contextSwitch)
        }
    }

    private func handleExternalProfileReload(_ reloaded: [DeckProfile]) {
        profiles = reloaded
        contextWatcher?.refreshCurrentApplication()
        if let matched = ContextMatcher.match(activeApp: activeApp, profiles: reloaded, pinnedProfileId: pinnedProfileId) {
            activateProfile(matched, reason: .profileEdited)
        }
    }

    private func activateProfile(_ profile: DeckProfile, reason: ProfileActivateReason) {
        // Safety invariant: release any held modifier keys before morphing the deck
        actionRouter.hotkeyExecutor.releaseAllHeldKeys()
        activeProfile = profile
        broadcastProfileActivation(profile, reason: reason)
    }

    private func broadcastProfileActivation(_ profile: DeckProfile, reason: ProfileActivateReason) {
        let sanitized = profile.clientSanitized()
        let app = activeApp
        let available = profiles.map { $0.summary() }
        let initial = actionRouter.currentInitialState(for: profile)
        Task {
            await server.broadcast { client in
                Self.tailorActivateMessage(
                    for: client,
                    reason: reason,
                    sanitizedProfile: sanitized,
                    activeApp: app,
                    availableProfiles: available,
                    initialState: initial
                )
            }
        }
    }

    public func dismissActionDiagnostics() {
        recentActionDiagnostics.removeAll()
    }

    private func recordActionDiagnostic(_ diagnostic: ActionDiagnostic) {
        if diagnostic.code == .accessibilityNotTrusted {
            refreshAccessibilityStatus(prompt: false)
        }
        recentActionDiagnostics.append(diagnostic)
        if recentActionDiagnostics.count > 20 {
            recentActionDiagnostics.removeFirst(recentActionDiagnostics.count - 20)
        }
    }

    private func broadcastCurrentAudioState() {
        guard let profile = activeProfile else { return }
        let updates = actionRouter.audioWidgetStates(for: profile)
        guard !updates.isEmpty else { return }
        Task {
            await server.broadcast { client in
                guard client.negotiatedCapabilities.contains("live_feedback") else {
                    return nil as StatePatchMessage?
                }
                return StatePatchMessage(v: client.negotiatedProtocolVersion, updates: updates)
            }
        }
    }

    private func broadcastWatcherState() {
        guard let profile = activeProfile else { return }
        let updates = watcherCoordinator.watcherWidgetStates(for: profile)
        guard !updates.isEmpty else { return }
        Task {
            await server.broadcast { client in
                guard client.negotiatedCapabilities.contains("live_feedback") else {
                    return nil as StatePatchMessage?
                }
                return StatePatchMessage(v: client.negotiatedProtocolVersion, updates: updates)
            }
        }
    }

    private nonisolated static func tailorActivateMessage(
        for client: ConnectedClientInfo,
        reason: ProfileActivateReason,
        sanitizedProfile: DeckProfile,
        activeApp: ActiveAppInfo?,
        availableProfiles: [ProfileSummary],
        initialState: [String: WidgetState]
    ) -> ProfileActivateMessage {
        let includeApp = client.negotiatedCapabilities.contains("context_switch")
        let includeState = client.negotiatedCapabilities.contains("live_feedback")
        let supportsTolerantGrid = client.negotiatedCapabilities.contains("tolerant_grid")

        var profileForClient = sanitizedProfile
        if profileForClient.widgets.contains(where: { $0.bindings != nil }) {
            reportIssue("SECURITY INVARIANT VIOLATION: unsanitized widget bindings reached profile.activate broadcast.")
            profileForClient = profileForClient.clientSanitized()
        }
        var stateForClient = initialState
        if !supportsTolerantGrid {
            let filteredWidgets = sanitizedProfile.widgets.filter { $0.type != .unknown }
            if filteredWidgets.count != sanitizedProfile.widgets.count {
                let allowedIds = Set(filteredWidgets.map(\.id))
                profileForClient.widgets = filteredWidgets
                stateForClient = initialState.filter { allowedIds.contains($0.key) }
            }
        }

        return ProfileActivateMessage(
            v: client.negotiatedProtocolVersion,
            reason: reason,
            activeApp: includeApp ? activeApp : nil,
            availableProfiles: availableProfiles,
            profile: profileForClient,
            initialState: includeState ? stateForClient : nil
        )
    }

    public static func defaultStorageDirectory(for environment: MacroDeckEnvironment = .production) -> URL {
        environment.storageDirectory()
    }

    public static func locateWorkspaceFixtures(bundle: Bundle = .main) -> URL? {
        var candidates: [URL] = []
        if let resourceURL = bundle.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("fixtures", isDirectory: true))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("protocol/fixtures", isDirectory: true))
        candidates.append(cwd.appendingPathComponent("../../protocol/fixtures", isDirectory: true))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
