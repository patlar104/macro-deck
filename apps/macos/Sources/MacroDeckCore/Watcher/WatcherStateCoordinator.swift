import AppKit
import ApplicationServices
import Foundation

public struct WatcherAppObservation: Sendable, Equatable {
    public var bundleId: String
    public var appName: String
    public var pid: Int32
    public var windowTitle: String?
    public var forceScan: Bool

    public init(
        bundleId: String,
        appName: String,
        pid: Int32,
        windowTitle: String? = nil,
        forceScan: Bool = true
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.forceScan = forceScan
    }
}

public protocol WatcherAppObserving: AnyObject, Sendable {
    func start(
        whitelistedBundleIdsProvider: @escaping @Sendable () -> Set<String>,
        onTargetChanged: @escaping @Sendable (WatcherAppObservation) -> Void
    )
    func stop()
    func refresh()
}

private final class WeakObserverBox {
    weak var owner: WorkspaceWatcherAppObserver?
    init(_ owner: WorkspaceWatcherAppObserver) {
        self.owner = owner
    }
}

private struct AXObserverCleanupPayload: @unchecked Sendable {
    let workspaceObserver: NSObjectProtocol?
    let axObserver: AXObserver?
    let appElement: AXUIElement?
    let windowElement: AXUIElement?
    let refconBox: Unmanaged<WeakObserverBox>?

    func performOnMain() {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let observer = axObserver {
            if let winEl = windowElement {
                AXObserverRemoveNotification(observer, winEl, kAXTitleChangedNotification as CFString)
            }
            if let appEl = appElement {
                AXObserverRemoveNotification(observer, appEl, kAXFocusedWindowChangedNotification as CFString)
                AXObserverRemoveNotification(observer, appEl, kAXTitleChangedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        refconBox?.release()
    }
}

/// Observes `NSWorkspace.didActivateApplicationNotification` and attaches an `AXObserver`
/// ONLY when the frontmost application is in `whitelistedTargetBundleIds` and Accessibility
/// trust is granted, keeping `AppContextWatcher` untouched.
public final class WorkspaceWatcherAppObserver: WatcherAppObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var whitelistedBundleIdsProvider: (@Sendable () -> Set<String>)?
    private var onTargetChanged: (@Sendable (WatcherAppObservation) -> Void)?

    // Main-thread-only observer state
    private var workspaceObserver: NSObjectProtocol?
    private var currentAXObserver: AXObserver?
    private var currentObservedAppElement: AXUIElement?
    private var currentObservedWindowElement: AXUIElement?
    private var currentRefconBox: Unmanaged<WeakObserverBox>?
    private var currentObservation: WatcherAppObservation?

    public init() {}

    deinit {
        let payload = AXObserverCleanupPayload(
            workspaceObserver: workspaceObserver,
            axObserver: currentAXObserver,
            appElement: currentObservedAppElement,
            windowElement: currentObservedWindowElement,
            refconBox: currentRefconBox
        )
        workspaceObserver = nil
        currentAXObserver = nil
        currentObservedAppElement = nil
        currentObservedWindowElement = nil
        currentRefconBox = nil
        if Thread.isMainThread {
            payload.performOnMain()
        } else {
            DispatchQueue.main.async {
                payload.performOnMain()
            }
        }
    }

    public func start(
        whitelistedBundleIdsProvider: @escaping @Sendable () -> Set<String>,
        onTargetChanged: @escaping @Sendable (WatcherAppObservation) -> Void
    ) {
        lock.withLock {
            self.whitelistedBundleIdsProvider = whitelistedBundleIdsProvider
            self.onTargetChanged = onTargetChanged
        }

        DispatchQueue.main.async { [weak self] in
            self?.installWorkspaceObserverOnMain()
        }
    }

    public func stop() {
        lock.withLock {
            self.whitelistedBundleIdsProvider = nil
            self.onTargetChanged = nil
        }

        if Thread.isMainThread {
            teardownOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.teardownOnMain()
            }
        }
    }

    public func refresh() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let frontmost = NSWorkspace.shared.frontmostApplication {
                self.handleActivatedApplicationOnMain(frontmost)
            }
        }
    }

    private func installWorkspaceObserverOnMain() {
        teardownOnMain()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self?.handleActivatedApplicationOnMain(app)
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication {
            handleActivatedApplicationOnMain(frontmost)
        }
    }

    private func teardownOnMain() {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        teardownAXObserverOnMain()
        currentObservation = nil
    }

    private func handleActivatedApplicationOnMain(_ app: NSRunningApplication) {
        teardownAXObserverOnMain()

        let (provider, callback) = lock.withLock { (whitelistedBundleIdsProvider, onTargetChanged) }
        guard let provider, let callback else { return }

        let bundleId = app.bundleIdentifier ?? "unknown.bundle"
        let name = app.localizedName ?? bundleId
        let pid = app.processIdentifier
        let isWhitelisted = provider().contains(bundleId)

        var title: String?
        if isWhitelisted, AXIsProcessTrusted() {
            attachAXObserverOnMain(pid: pid)
            title = readFocusedWindowTitle(pid: pid)
        }

        let observation = WatcherAppObservation(
            bundleId: bundleId,
            appName: name,
            pid: pid,
            windowTitle: title,
            forceScan: true
        )
        currentObservation = observation
        callback(observation)
    }

    private func attachAXObserverOnMain(pid: pid_t) {
        guard pid > 0 else { return }

        var observer: AXObserver?
        let axCallback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<WeakObserverBox>.fromOpaque(refcon).takeUnretainedValue()
            guard let instance = box.owner else { return }
            let notifName = notification as String
            DispatchQueue.main.async { [weak instance] in
                instance?.handleAXNotificationOnMain(notifName)
            }
        }

        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let retainedBox = Unmanaged.passRetained(WeakObserverBox(self))
        let refcon = retainedBox.toOpaque()

        AXObserverAddNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appElement, kAXTitleChangedNotification as CFString, refcon)

        if let focusedWindow = copyFocusedWindow(appElement: appElement) {
            AXObserverAddNotification(observer, focusedWindow, kAXTitleChangedNotification as CFString, refcon)
            currentObservedWindowElement = focusedWindow
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        currentAXObserver = observer
        currentObservedAppElement = appElement
        currentRefconBox = retainedBox
    }

    private func teardownAXObserverOnMain() {
        let payload = AXObserverCleanupPayload(
            workspaceObserver: nil,
            axObserver: currentAXObserver,
            appElement: currentObservedAppElement,
            windowElement: currentObservedWindowElement,
            refconBox: currentRefconBox
        )
        currentAXObserver = nil
        currentObservedAppElement = nil
        currentObservedWindowElement = nil
        currentRefconBox = nil
        payload.performOnMain()
    }

    private func handleAXNotificationOnMain(_ notification: String) {
        guard let observer = currentAXObserver,
              let appElement = currentObservedAppElement,
              let retainedBox = currentRefconBox,
              var observation = currentObservation else {
            return
        }

        let (provider, callback) = lock.withLock { (whitelistedBundleIdsProvider, onTargetChanged) }
        guard let provider, let callback, provider().contains(observation.bundleId) else {
            return
        }

        let focusedWindowChanged = (notification == (kAXFocusedWindowChangedNotification as String))
        if focusedWindowChanged {
            if let prevWin = currentObservedWindowElement {
                AXObserverRemoveNotification(observer, prevWin, kAXTitleChangedNotification as CFString)
                currentObservedWindowElement = nil
            }
            if let focusedWin = copyFocusedWindow(appElement: appElement) {
                let refcon = retainedBox.toOpaque()
                AXObserverAddNotification(observer, focusedWin, kAXTitleChangedNotification as CFString, refcon)
                currentObservedWindowElement = focusedWin
            }
        }

        let newTitle = readWindowTitle(from: currentObservedWindowElement ?? copyFocusedWindow(appElement: appElement))
        if focusedWindowChanged || newTitle != observation.windowTitle {
            observation.windowTitle = newTitle
            observation.forceScan = true
            currentObservation = observation
            callback(observation)
        }
    }

    private func copyFocusedWindow(appElement: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private func readFocusedWindowTitle(pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        return readWindowTitle(from: copyFocusedWindow(appElement: appElement))
    }

    private func readWindowTitle(from windowElement: AXUIElement?) -> String? {
        guard let windowElement else { return nil }
        var titleValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleValue)
        guard status == .success else { return nil }
        return titleValue as? String
    }
}

public struct WatcherPermissionHealth: Sendable, Equatable {
    public var accessibilityTrusted: Bool
    public var screenRecordingAuthorized: Bool
    public var chromiumStatus: ChromiumBridgeStatus
    public var screenStatus: ScreenWatcherStatus

    public init(
        accessibilityTrusted: Bool = false,
        screenRecordingAuthorized: Bool = false,
        chromiumStatus: ChromiumBridgeStatus = .idle,
        screenStatus: ScreenWatcherStatus = .idle
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.screenRecordingAuthorized = screenRecordingAuthorized
        self.chromiumStatus = chromiumStatus
        self.screenStatus = screenStatus
    }
}

public final class WatcherStateCoordinator: WatcherActionHandling, WatcherStateProviding, @unchecked Sendable {
    public var onStatusChanged: (@Sendable (WatcherStatusSnapshot) -> Void)? {
        get { lock.withLock { _onStatusChanged } }
        set { lock.withLock { _onStatusChanged = newValue } }
    }

    private let lock = NSLock()
    private let configStore: WatcherConfigStore?
    private let chromiumBridge: any ChromiumBridging
    private let axMatcher: AXTargetMatcher
    private let screenCapture: any ScreenCapturing
    private let screenWatcher: VisionScreenWatcher
    private let hotkeyExecutor: HotkeyExecutor
    private let audioController: any SystemAudioControlling
    private let nextEpisodeResolver: NextEpisodeResolver
    private let appObserver: any WatcherAppObserving
    private let nowProvider: @Sendable () -> Date

    private var _onStatusChanged: (@Sendable (WatcherStatusSnapshot) -> Void)?
    private var snapshot: WatcherStatusSnapshot
    private var configuration: WatcherConfiguration
    private var inFlightTasks: [UUID: Task<Void, Never>] = [:]
    private var scanLoopTask: Task<Void, Never>?
    private var lastAutomatedClickAt: Date?
    private var lastClickBySignature: [String: Date] = [:]
    private var isRunning: Bool = false
    private var isScanInFlight: Bool = false
    private var pendingForceScan: Bool = false
    private var stateEpoch: UInt64 = 0

    public init(
        configuration: WatcherConfiguration? = nil,
        configStore: WatcherConfigStore? = nil,
        chromiumBridge: any ChromiumBridging = ChromiumBridge(),
        axMatcher: AXTargetMatcher = AXTargetMatcher(),
        screenCapture: any ScreenCapturing = ScreenCaptureKitProvider(),
        screenWatcher: VisionScreenWatcher? = nil,
        hotkeyExecutor: HotkeyExecutor = HotkeyExecutor(),
        audioController: any SystemAudioControlling = CoreAudioExecutor(),
        shiftNDispatcher: (any ShiftNDispatching)? = nil,
        nextEpisodeResolver: NextEpisodeResolver? = nil,
        appObserver: (any WatcherAppObserving)? = nil,
        initialMode: WatcherMode = .paused,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let resolvedConfig = configuration ?? configStore?.load() ?? WatcherConfiguration()
        let resolvedScreenWatcher = screenWatcher ?? VisionScreenWatcher(screenCapture: screenCapture)
        let resolvedShiftN = shiftNDispatcher ?? SystemShiftNDispatcher(hotkeyExecutor: hotkeyExecutor)
        let resolvedNextEp = nextEpisodeResolver ?? NextEpisodeResolver(
            chromiumBridge: chromiumBridge,
            shiftNDispatcher: resolvedShiftN,
            screenCapture: screenCapture,
            screenWatcher: resolvedScreenWatcher
        )

        self.configStore = configStore
        self.chromiumBridge = chromiumBridge
        self.axMatcher = axMatcher
        self.screenCapture = screenCapture
        self.screenWatcher = resolvedScreenWatcher
        self.hotkeyExecutor = hotkeyExecutor
        self.audioController = audioController
        self.nextEpisodeResolver = resolvedNextEp
        self.appObserver = appObserver ?? WorkspaceWatcherAppObserver()
        self.nowProvider = nowProvider

        self.configuration = resolvedConfig
        self.snapshot = WatcherStatusSnapshot(
            mode: initialMode,
            activeTarget: nil,
            lastAction: nil,
            playbackSpeed: 1.0,
            isMuted: audioController.isMuted(),
            chromiumStatus: .idle,
            screenStatus: .idle,
            updatedAt: nowProvider()
        )
    }

    // MARK: - Lifecycle

    public func start() {
        let alreadyRunning = lock.withLock { () -> Bool in
            if isRunning { return true }
            isRunning = true
            return false
        }
        guard !alreadyRunning else { return }

        appObserver.start(
            whitelistedBundleIdsProvider: { [weak self] in
                guard let self else { return [] }
                return self.lock.withLock { Set(self.configuration.whitelistedTargetBundleIds) }
            },
            onTargetChanged: { [weak self] observation in
                self?.handleObservedTarget(observation)
            }
        )

        startScanLoopIfNeeded()
    }

    public func stop() {
        let (tasksToCancel, loopToCancel) = lock.withLock { () -> ([Task<Void, Never>], Task<Void, Never>?) in
            isRunning = false
            stateEpoch &+= 1
            let tasks = Array(inFlightTasks.values)
            inFlightTasks.removeAll()
            let loop = scanLoopTask
            scanLoopTask = nil
            return (tasks, loop)
        }

        loopToCancel?.cancel()
        for task in tasksToCancel {
            task.cancel()
        }
        appObserver.stop()
        hotkeyExecutor.releaseAllHeldKeys()
    }

    // MARK: - State Inspection & Configuration

    public func currentSnapshot() -> WatcherStatusSnapshot {
        lock.withLock { snapshot }
    }

    public func currentConfiguration() -> WatcherConfiguration {
        lock.withLock { configuration }
    }

    public func permissionHealth() -> WatcherPermissionHealth {
        let snap = currentSnapshot()
        return WatcherPermissionHealth(
            accessibilityTrusted: axMatcher.isTrusted(),
            screenRecordingAuthorized: screenCapture.isAuthorized(),
            chromiumStatus: snap.chromiumStatus,
            screenStatus: snap.screenStatus
        )
    }

    public func updateConfiguration(_ newConfig: WatcherConfiguration) throws {
        try configStore?.save(newConfig)
        let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            configuration = newConfig
            if var target = snapshot.activeTarget {
                target.isChromium = newConfig.isChromium(bundleId: target.bundleId)
                target.isWhitelisted = newConfig.isWhitelisted(bundleId: target.bundleId)
                snapshot.activeTarget = target
            }
            snapshot.updatedAt = nowProvider()
            return (snapshot, _onStatusChanged)
        }
        appObserver.refresh()
        callback?(snap)
    }

    // MARK: - Mode Controls (Synchronous)

    public func emergencyStop() {
        let now = nowProvider()
        let (tasksToCancel, loopToCancel, snap, callback) = lock.withLock {
            () -> ([Task<Void, Never>], Task<Void, Never>?, WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            stateEpoch &+= 1
            pendingForceScan = false
            snapshot.mode = .emergencyStopped
            snapshot.lastAction = WatcherActionRecord(
                kind: .emergencyStopped,
                summary: "Emergency Kill Switch activated",
                shortLabel: "STOPPED",
                tier: .shortcut,
                targetBundleId: snapshot.activeTarget?.bundleId,
                timestamp: now
            )
            snapshot.updatedAt = now
            let tasks = Array(inFlightTasks.values)
            inFlightTasks.removeAll()
            let loop = scanLoopTask
            scanLoopTask = nil
            return (tasks, loop, snapshot, _onStatusChanged)
        }

        loopToCancel?.cancel()
        for task in tasksToCancel {
            task.cancel()
        }
        hotkeyExecutor.releaseAllHeldKeys()
        callback?(snap)
    }

    public func togglePause() {
        let now = nowProvider()
        let (shouldRestartScanning, snap, callback) = lock.withLock {
            () -> (Bool, WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            stateEpoch &+= 1
            let nextMode: WatcherMode = (snapshot.mode == .active) ? .paused : .active
            snapshot.mode = nextMode
            snapshot.updatedAt = now
            let triggerScan = (nextMode == .active) && isRunning
            if triggerScan {
                pendingForceScan = true
            }
            return (triggerScan, snapshot, _onStatusChanged)
        }

        callback?(snap)
        if shouldRestartScanning {
            startScanLoopIfNeeded()
            scheduleImmediateScan(forceScan: true)
        }
    }

    public func resume() {
        let now = nowProvider()
        let (shouldRestartScanning, snap, callback) = lock.withLock {
            () -> (Bool, WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            stateEpoch &+= 1
            snapshot.mode = .active
            snapshot.updatedAt = now
            let triggerScan = isRunning
            if triggerScan {
                pendingForceScan = true
            }
            return (triggerScan, snapshot, _onStatusChanged)
        }

        callback?(snap)
        if shouldRestartScanning {
            startScanLoopIfNeeded()
            scheduleImmediateScan(forceScan: true)
        }
    }

    // MARK: - WatcherActionHandling & WatcherStateProviding

    public func dispatchWatcherCommand(_ command: WatcherCommand, playbackRate: Double? = nil) {
        switch command {
        case .emergencyStop:
            emergencyStop()
            return
        case .togglePause:
            togglePause()
            return
        case .resume:
            resume()
            return
        case .skipIntro, .nextEpisode, .speedStep, .speedSet, .speedReset, .toggleMute, .toggleFullscreen:
            break
        }

        let launchContext = lock.withLock { () -> (UInt64, WatcherTargetInfo?, WatcherConfiguration, Double, Bool, ChromiumBridgeStatus)? in
            guard snapshot.mode != .emergencyStopped else {
                return nil
            }
            return (
                stateEpoch,
                snapshot.activeTarget,
                configuration,
                snapshot.playbackSpeed,
                snapshot.isMuted,
                snapshot.chromiumStatus
            )
        }

        guard let (epoch, target, config, currentSpeed, currentMuted, currentChromiumStatus) = launchContext else {
            return
        }

        let taskId = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.removeTask(id: taskId) }
            guard !Task.isCancelled, self.canCommitR2(epoch: epoch) else { return }

            switch command {
            case .skipIntro:
                await self.performSkipIntro(epoch: epoch, target: target, config: config)
            case .nextEpisode:
                await self.performNextEpisode(
                    epoch: epoch,
                    target: target,
                    config: config,
                    currentChromiumStatus: currentChromiumStatus
                )
            case .speedStep:
                let steps = config.speedSteps.sorted()
                let nextRate = steps.first(where: { $0 > currentSpeed + 0.001 }) ?? (steps.first ?? 1.0)
                await self.performSpeedChange(
                    targetRate: nextRate,
                    isReset: false,
                    epoch: epoch,
                    target: target,
                    currentSpeed: currentSpeed
                )
            case .speedSet:
                let clampedRate = min(max(playbackRate ?? 1.0, 0.25), 16.0)
                await self.performSpeedChange(
                    targetRate: clampedRate,
                    isReset: false,
                    epoch: epoch,
                    target: target,
                    currentSpeed: currentSpeed
                )
            case .speedReset:
                await self.performSpeedChange(
                    targetRate: 1.0,
                    isReset: true,
                    epoch: epoch,
                    target: target,
                    currentSpeed: currentSpeed
                )
            case .toggleMute:
                await self.performToggleMute(
                    epoch: epoch,
                    target: target,
                    currentMuted: currentMuted
                )
            case .toggleFullscreen:
                await self.performToggleFullscreen(epoch: epoch, target: target)
            case .emergencyStop, .togglePause, .resume:
                break
            }
        }

        lock.withLock {
            if epoch == stateEpoch && snapshot.mode != .emergencyStopped {
                inFlightTasks[taskId] = task
            } else {
                task.cancel()
            }
        }
    }

    public func watcherWidgetStates(for profile: DeckProfile) -> [String: WidgetState] {
        currentSnapshot().widgetStates(for: profile)
    }

    // MARK: - Target Observation & Scan Loop

    public func handleObservedTarget(_ observation: WatcherAppObservation) {
        screenWatcher.resetFrameDiff()

        let (shouldScan, snap, callback) = lock.withLock {
            () -> (Bool, WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            let isChromium = configuration.isChromium(bundleId: observation.bundleId)
            let isWhitelisted = configuration.isWhitelisted(bundleId: observation.bundleId)
            let target = WatcherTargetInfo(
                bundleId: observation.bundleId,
                appName: observation.appName,
                pid: observation.pid,
                windowTitle: observation.windowTitle,
                isChromium: isChromium,
                isWhitelisted: isWhitelisted
            )
            snapshot.activeTarget = target
            snapshot.updatedAt = nowProvider()

            let canScan = isRunning && snapshot.mode == .active && isWhitelisted && observation.forceScan
            if canScan {
                pendingForceScan = true
            }
            return (canScan, snapshot, _onStatusChanged)
        }

        callback?(snap)
        if shouldScan {
            scheduleImmediateScan(forceScan: true)
        }
    }

    public func runScanCycle(forceScan: Bool = false) async {
        let cycleState = lock.withLock { () -> (UInt64, WatcherTargetInfo, WatcherConfiguration)? in
            guard snapshot.mode == .active,
                  let target = snapshot.activeTarget,
                  target.isWhitelisted,
                  !isScanInFlight else {
                return nil
            }
            isScanInFlight = true
            pendingForceScan = false
            return (stateEpoch, target, configuration)
        }

        guard let (epoch, target, config) = cycleState else {
            return
        }

        defer {
            let shouldFollowUp = lock.withLock { () -> Bool in
                isScanInFlight = false
                return isRunning && pendingForceScan && snapshot.mode == .active
            }
            if shouldFollowUp {
                scheduleImmediateScan(forceScan: true)
            }
        }

        var tier1Acted = false

        // Tier 1: Chromium DOM Watcher
        if target.isChromium {
            do {
                let domResult = try await chromiumBridge.evaluateDOMWatcherTick(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    config: config
                )
                guard !Task.isCancelled else { return }

                let now = nowProvider()
                let (recorded, snap, callback) = lock.withLock {
                    () -> (Bool, WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
                    guard epoch == stateEpoch, snapshot.mode == .active else {
                        return (false, snapshot, nil)
                    }
                    let prevChromiumStatus = snapshot.chromiumStatus
                    let prevSpeed = snapshot.playbackSpeed
                    let prevMuted = snapshot.isMuted

                    snapshot.chromiumStatus = .ready

                    if !domResult.adShowing && domResult.foundVideo {
                        if let rate = domResult.playbackRate {
                            snapshot.playbackSpeed = rate
                        }
                        if let muted = domResult.muted {
                            snapshot.isMuted = muted
                        }
                    }

                    let stateChanged = (snapshot.chromiumStatus != prevChromiumStatus)
                        || (snapshot.playbackSpeed != prevSpeed)
                        || (snapshot.isMuted != prevMuted)

                    var actionRecord: WatcherActionRecord?
                    var actedSignature: String?

                    if domResult.clickedSkip {
                        let sig = domResult.clickSignature ?? "skip_ad"
                        if canPerformAutomatedClickLocked(signature: sig, at: now, config: config) {
                            let label = domResult.clickedLabel ?? (sig == "skip_intro" ? "Skip Intro" : "Skip Ad")
                            actionRecord = WatcherActionRecord(
                                kind: sig == "skip_intro" ? .skipIntroClick : .skipAdClick,
                                summary: "DOM clicked \"\(label)\" in \(target.displayName)",
                                shortLabel: sig == "skip_intro" ? "SKIP INTRO" : "SKIP AD",
                                tier: .tier1DOM,
                                targetBundleId: target.bundleId,
                                timestamp: now
                            )
                            actedSignature = sig
                        }
                    } else if domResult.adAction == "seek_end_fallback" {
                        if canPerformAutomatedClickLocked(signature: "skip_ad", at: now, config: config) {
                            actionRecord = WatcherActionRecord(
                                kind: .adSeekFallback,
                                summary: "DOM seeked ad to end (clamped speed fallback) in \(target.displayName)",
                                shortLabel: "AD SEEK",
                                tier: .tier1DOM,
                                targetBundleId: target.bundleId,
                                timestamp: now
                            )
                            actedSignature = "skip_ad"
                        }
                    } else if domResult.adAction == "fast_forward_16x" {
                        if canPerformAutomatedClickLocked(signature: "skip_ad", at: now, config: config) {
                            actionRecord = WatcherActionRecord(
                                kind: .adFastForward,
                                summary: "DOM fast-forwarded ad at 16x in \(target.displayName)",
                                shortLabel: "AD 16X",
                                tier: .tier1DOM,
                                targetBundleId: target.bundleId,
                                timestamp: now
                            )
                            actedSignature = "skip_ad"
                        }
                    } else if domResult.dismissedOverlayCount > 0 {
                        if canPerformAutomatedClickLocked(signature: "dismiss_overlay", at: now, config: config) {
                            actionRecord = WatcherActionRecord(
                                kind: .overlayDismissed,
                                summary: "DOM dismissed \(domResult.dismissedOverlayCount) overlay(s) in \(target.displayName)",
                                shortLabel: "DISMISS",
                                tier: .tier1DOM,
                                targetBundleId: target.bundleId,
                                timestamp: now
                            )
                            actedSignature = "dismiss_overlay"
                        }
                    }

                    if let sig = actedSignature, let record = actionRecord {
                        recordAutomatedClickLocked(signature: sig, at: now)
                        snapshot.lastAction = record
                        snapshot.updatedAt = now
                        return (true, snapshot, _onStatusChanged)
                    }

                    let tier1DidAct = domResult.clickedSkip
                        || domResult.dismissedOverlayCount > 0
                        || domResult.adAction == "fast_forward_16x"
                        || domResult.adAction == "seek_end_fallback"
                    if stateChanged {
                        snapshot.updatedAt = now
                        return (tier1DidAct, snapshot, _onStatusChanged)
                    }
                    return (tier1DidAct, snapshot, nil)
                }

                if let callback {
                    callback(snap)
                }
                tier1Acted = recorded
            } catch let error as ChromiumBridgeError {
                guard !Task.isCancelled else { return }
                let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
                    guard epoch == stateEpoch else { return (snapshot, nil) }
                    if snapshot.chromiumStatus != error.status {
                        snapshot.chromiumStatus = error.status
                        snapshot.updatedAt = nowProvider()
                        return (snapshot, _onStatusChanged)
                    }
                    return (snapshot, nil)
                }
                callback?(snap)
            } catch {
                guard !Task.isCancelled else { return }
            }
        }

        guard !tier1Acted, !Task.isCancelled else {
            return
        }

        // Gate Tier 2 against cross-tier cooldown & signature dedupe windows
        let tier2Plan = lock.withLock { () -> WatcherConfiguration? in
            guard epoch == stateEpoch,
                  snapshot.mode == .active,
                  let currentTarget = snapshot.activeTarget,
                  currentTarget.isWhitelisted else {
                return nil
            }
            let now = nowProvider()
            if let lastClick = lastAutomatedClickAt,
               now.timeIntervalSince(lastClick) < config.postClickCooldownSeconds {
                return nil
            }

            var filtered = config
            if !isSignatureEligibleLocked("skip_ad", at: now, config: config) {
                filtered.autoSkipAds = false
            }
            if !isSignatureEligibleLocked("skip_intro", at: now, config: config) {
                filtered.autoSkipIntro = false
            }
            if !isSignatureEligibleLocked("dismiss_overlay", at: now, config: config) {
                filtered.autoDismissOverlays = false
            }
            guard filtered.autoSkipAds || filtered.autoSkipIntro || filtered.autoDismissOverlays else {
                return nil
            }
            return filtered
        }

        guard let effectiveConfig = tier2Plan else {
            return
        }

        // Tier 2A: Accessibility Target Matching
        if axMatcher.isTrusted(),
           let axMatch = axMatcher.findMatch(for: target, configuration: effectiveConfig) {
            guard !Task.isCancelled else { return }
            let now = nowProvider()
            let allowedToPress = lock.withLock { () -> Bool in
                guard epoch == stateEpoch,
                      snapshot.mode == .active,
                      snapshot.activeTarget?.isWhitelisted == true else {
                    return false
                }
                return canPerformAutomatedClickLocked(signature: axMatch.signature, at: now, config: config)
            }

            if allowedToPress && axMatcher.press(axMatch, target: target) {
                let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
                    guard epoch == stateEpoch, snapshot.mode == .active else {
                        return (snapshot, nil)
                    }
                    recordAutomatedClickLocked(signature: axMatch.signature, at: now)
                    snapshot.screenStatus = .ready
                    snapshot.lastAction = WatcherActionRecord(
                        kind: axMatch.actionKind,
                        summary: "AX pressed \"\(axMatch.matchedText)\" in \(target.displayName)",
                        shortLabel: shortLabel(for: axMatch.actionKind),
                        tier: .tier2AX,
                        targetBundleId: target.bundleId,
                        timestamp: now
                    )
                    snapshot.updatedAt = now
                    return (snapshot, _onStatusChanged)
                }
                callback?(snap)
                return
            }
        }

        guard !Task.isCancelled else { return }

        // Tier 2B: Vision OCR Screen Watcher
        let canDispatchScanClick: @Sendable () -> Bool = { [weak self] in
            guard !Task.isCancelled, let self else { return false }
            return self.lock.withLock {
                self.stateEpoch == epoch
                    && self.snapshot.mode == .active
                    && self.snapshot.activeTarget?.isWhitelisted == true
            }
        }
        let ocrResult = await screenWatcher.detectAndEvaluate(
            target: target,
            config: effectiveConfig,
            forceScan: forceScan,
            canDispatchClick: canDispatchScanClick
        )
        guard !Task.isCancelled else { return }

        let now = nowProvider()
        let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            guard epoch == stateEpoch else { return (snapshot, nil) }

            let statusChanged = (snapshot.screenStatus != ocrResult.status)
            snapshot.screenStatus = ocrResult.status

            if ocrResult.clicked, let match = ocrResult.match, snapshot.mode == .active {
                recordAutomatedClickLocked(signature: match.signature, at: now)
                snapshot.lastAction = ocrResult.actionRecord
                snapshot.updatedAt = now
                return (snapshot, _onStatusChanged)
            }
            if statusChanged {
                snapshot.updatedAt = now
                return (snapshot, _onStatusChanged)
            }
            return (snapshot, nil)
        }
        callback?(snap)
    }

    // MARK: - Private Scan Loop & Task Tracking

    private func startScanLoopIfNeeded() {
        let shouldStart = lock.withLock { () -> Bool in
            guard isRunning, snapshot.mode == .active, scanLoopTask == nil else {
                return false
            }
            return true
        }
        guard shouldStart else { return }

        let loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let (running, mode, interval) = self.lock.withLock {
                    (self.isRunning, self.snapshot.mode, self.configuration.scanIntervalSeconds)
                }
                guard running else { break }

                if mode == .active {
                    await self.runScanCycle(forceScan: false)
                }

                let sleepNanos = UInt64(max(0.25, interval) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNanos)
            }
        }

        lock.withLock {
            if isRunning && snapshot.mode == .active && scanLoopTask == nil {
                scanLoopTask = loop
            } else {
                loop.cancel()
            }
        }
    }

    private func scheduleImmediateScan(forceScan: Bool) {
        let launchEpoch = lock.withLock { () -> UInt64? in
            guard isRunning && snapshot.mode == .active else { return nil }
            return stateEpoch
        }
        guard let epoch = launchEpoch else { return }

        let taskId = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.removeTask(id: taskId) }
            let canRun = self.lock.withLock {
                self.isRunning && self.stateEpoch == epoch && self.snapshot.mode == .active
            }
            guard !Task.isCancelled, canRun else { return }
            await self.runScanCycle(forceScan: forceScan)
        }
        lock.withLock {
            if isRunning && epoch == stateEpoch && snapshot.mode == .active {
                inFlightTasks[taskId] = task
            } else {
                task.cancel()
            }
        }
    }

    private func removeTask(id: UUID) {
        lock.withLock {
            _ = inFlightTasks.removeValue(forKey: id)
        }
    }

    // MARK: - Private R2 Implementations

    private func performSkipIntro(epoch: UInt64, target: WatcherTargetInfo?, config: WatcherConfiguration) async {
        // 1. Chromium DOM seek +85s
        if let target, target.isChromium, target.isWhitelisted {
            do {
                let domResult = try await chromiumBridge.executePlaybackScript(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    script: ChromiumDOMScripts.skipIntroScript(seconds: config.skipIntroSeconds)
                )
                guard !Task.isCancelled else { return }
                if domResult.foundVideo {
                    let record = WatcherActionRecord(
                        kind: .skipIntroSeek,
                        summary: "Skipped intro +\(Int(config.skipIntroSeconds))s in \(target.displayName)",
                        shortLabel: "+\(Int(config.skipIntroSeconds))S",
                        tier: .tier1DOM,
                        targetBundleId: target.bundleId,
                        timestamp: nowProvider()
                    )
                    commitR2Result(epoch: epoch, chromiumStatus: .ready, actionRecord: record)
                    return
                }
            } catch let error as ChromiumBridgeError {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: error.status)
            } catch {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: .scriptError)
            }
        }

        guard !Task.isCancelled else { return }

        // 2. Tier 2 AX / Vision "Skip Intro" click (strictly whitelisted target only)
        if let target, target.isWhitelisted {
            let introOnlyConfig = WatcherConfiguration(
                autoSkipAds: false,
                autoDismissOverlays: false,
                autoSkipIntro: true,
                ocrConfidenceThreshold: config.ocrConfidenceThreshold,
                preferFastOCR: config.preferFastOCR
            )

            if axMatcher.isTrusted(),
               let match = axMatcher.findMatch(for: target, configuration: introOnlyConfig),
               axMatcher.press(match, target: target) {
                let record = WatcherActionRecord(
                    kind: .skipIntroClick,
                    summary: "AX pressed \"\(match.matchedText)\" in \(target.displayName)",
                    shortLabel: "SKIP INTRO",
                    tier: .tier2AX,
                    targetBundleId: target.bundleId,
                    timestamp: nowProvider()
                )
                commitR2Result(epoch: epoch, screenStatus: .ready, actionRecord: record)
                return
            }

            if screenWatcher.isAuthorized() {
                let canDispatchR2Click: @Sendable () -> Bool = { [weak self] in
                    guard !Task.isCancelled, let self else { return false }
                    return self.lock.withLock {
                        self.stateEpoch == epoch
                            && self.snapshot.mode != .emergencyStopped
                            && self.snapshot.activeTarget?.isWhitelisted == true
                    }
                }
                let ocrResult = await screenWatcher.detectAndEvaluate(
                    target: target,
                    config: introOnlyConfig,
                    forceScan: true,
                    canDispatchClick: canDispatchR2Click
                )
                guard !Task.isCancelled else { return }
                if ocrResult.clicked {
                    commitR2Result(
                        epoch: epoch,
                        screenStatus: ocrResult.status,
                        actionRecord: ocrResult.actionRecord
                    )
                    return
                }
            }
        }

        guard !Task.isCancelled else { return }

        // 3. Player forward-seek shortcut fallback
        guard canCommitR2(epoch: epoch) else { return }
        hotkeyExecutor.tapHotkey(key: "right", modifiers: [], clientId: "watcher")
        let record = WatcherActionRecord(
            kind: .skipIntroSeek,
            summary: "Seeked forward (Right Arrow)" + (target.map { " in \($0.displayName)" } ?? ""),
            shortLabel: "SEEK FWD",
            tier: .shortcut,
            targetBundleId: target?.bundleId,
            timestamp: nowProvider()
        )
        commitR2Result(epoch: epoch, actionRecord: record)
    }

    private func performNextEpisode(
        epoch: UInt64,
        target: WatcherTargetInfo?,
        config: WatcherConfiguration,
        currentChromiumStatus: ChromiumBridgeStatus
    ) async {
        let canDispatchR2Click: @Sendable () -> Bool = { [weak self] in
            guard !Task.isCancelled, let self else { return false }
            return self.lock.withLock {
                self.stateEpoch == epoch && self.snapshot.mode != .emergencyStopped
            }
        }
        let resolution = await nextEpisodeResolver.resolve(
            target: target,
            config: config,
            currentChromiumStatus: currentChromiumStatus,
            canDispatchClick: canDispatchR2Click
        )
        guard !Task.isCancelled else { return }

        commitR2Result(
            epoch: epoch,
            chromiumStatus: resolution.chromiumStatus,
            screenStatus: resolution.screenStatus,
            actionRecord: resolution.actionRecord
        )
    }

    private func performSpeedChange(
        targetRate: Double,
        isReset: Bool,
        epoch: UInt64,
        target: WatcherTargetInfo?,
        currentSpeed: Double
    ) async {
        if let target, target.isChromium, target.isWhitelisted {
            do {
                let domResult = try await chromiumBridge.executePlaybackScript(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    script: ChromiumDOMScripts.setPlaybackRateScript(rate: targetRate)
                )
                guard !Task.isCancelled else { return }
                if domResult.foundVideo {
                    let actualRate = domResult.playbackRate ?? targetRate
                    let formatted = Self.formatRate(actualRate)
                    let record = WatcherActionRecord(
                        kind: .speedChanged,
                        summary: domResult.playbackRateClamped
                            ? "Playback speed clamped at \(formatted)x in \(target.displayName)"
                            : "Playback speed set to \(formatted)x in \(target.displayName)",
                        shortLabel: "\(formatted)X",
                        tier: .tier1DOM,
                        targetBundleId: target.bundleId,
                        timestamp: nowProvider()
                    )
                    commitR2Result(
                        epoch: epoch,
                        playbackSpeed: actualRate,
                        chromiumStatus: .ready,
                        actionRecord: record
                    )
                    return
                }
            } catch let error as ChromiumBridgeError {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: error.status)
            } catch {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: .scriptError)
            }
        }

        guard !Task.isCancelled, canCommitR2(epoch: epoch) else { return }

        // Whitelisted native media players (IINA / VLC) support bracket shortcuts
        if let target, target.isWhitelisted, ["com.colliderli.iina", "org.videolan.vlc"].contains(target.bundleId) {
            if isReset && target.bundleId == "org.videolan.vlc" {
                hotkeyExecutor.tapHotkey(key: "=", modifiers: [], clientId: "watcher")
            } else if targetRate > currentSpeed + 0.001 {
                hotkeyExecutor.tapHotkey(key: "]", modifiers: [], clientId: "watcher")
            } else if targetRate < currentSpeed - 0.001 {
                hotkeyExecutor.tapHotkey(key: "[", modifiers: [], clientId: "watcher")
            }
            let formatted = Self.formatRate(targetRate)
            let record = WatcherActionRecord(
                kind: .speedChanged,
                summary: "Playback speed shortcut (\(formatted)x) in \(target.displayName)",
                shortLabel: "\(formatted)X",
                tier: .shortcut,
                targetBundleId: target.bundleId,
                timestamp: nowProvider()
            )
            commitR2Result(epoch: epoch, playbackSpeed: targetRate, actionRecord: record)
            return
        }

        if isReset {
            let record = WatcherActionRecord(
                kind: .speedChanged,
                summary: "Speed reset to 1x",
                shortLabel: "1X",
                tier: .shortcut,
                targetBundleId: target?.bundleId,
                timestamp: nowProvider()
            )
            commitR2Result(epoch: epoch, playbackSpeed: 1.0, actionRecord: record)
        } else {
            let record = WatcherActionRecord(
                kind: .unsupportedControl,
                summary: "Speed requires Chromium DOM",
                shortLabel: "NO DOM",
                tier: .tier1DOM,
                targetBundleId: target?.bundleId,
                timestamp: nowProvider()
            )
            commitR2Result(epoch: epoch, actionRecord: record)
        }
    }

    private func performToggleMute(
        epoch: UInt64,
        target: WatcherTargetInfo?,
        currentMuted: Bool
    ) async {
        if let target, target.isChromium, target.isWhitelisted {
            do {
                let domResult = try await chromiumBridge.executePlaybackScript(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    script: ChromiumDOMScripts.toggleMuteScript()
                )
                guard !Task.isCancelled else { return }
                if domResult.foundVideo {
                    let nextMuted = domResult.muted ?? !currentMuted
                    let record = WatcherActionRecord(
                        kind: .muteToggled,
                        summary: nextMuted ? "Muted video in \(target.displayName)" : "Unmuted video in \(target.displayName)",
                        shortLabel: nextMuted ? "MUTED" : "AUDIO",
                        tier: .tier1DOM,
                        targetBundleId: target.bundleId,
                        timestamp: nowProvider()
                    )
                    commitR2Result(
                        epoch: epoch,
                        isMuted: nextMuted,
                        chromiumStatus: .ready,
                        actionRecord: record
                    )
                    return
                }
            } catch let error as ChromiumBridgeError {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: error.status)
            } catch {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: .scriptError)
            }
        }

        guard !Task.isCancelled, canCommitR2(epoch: epoch) else { return }

        let newMuted = audioController.toggleMute()
        let record = WatcherActionRecord(
            kind: .muteToggled,
            summary: newMuted ? "Muted system audio" : "Unmuted system audio",
            shortLabel: newMuted ? "MUTED" : "AUDIO",
            tier: .audioFallback,
            targetBundleId: target?.bundleId,
            timestamp: nowProvider()
        )
        commitR2Result(epoch: epoch, isMuted: newMuted, actionRecord: record)
    }

    private func performToggleFullscreen(epoch: UInt64, target: WatcherTargetInfo?) async {
        if let target, target.isChromium, target.isWhitelisted {
            do {
                let domResult = try await chromiumBridge.executePlaybackScript(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    script: ChromiumDOMScripts.toggleFullscreenScript()
                )
                guard !Task.isCancelled else { return }
                if domResult.foundVideo {
                    let record = WatcherActionRecord(
                        kind: .fullscreenToggled,
                        summary: "Toggled fullscreen in \(target.displayName)",
                        shortLabel: "FULLSCRN",
                        tier: .tier1DOM,
                        targetBundleId: target.bundleId,
                        timestamp: nowProvider()
                    )
                    commitR2Result(epoch: epoch, chromiumStatus: .ready, actionRecord: record)
                    return
                }
            } catch let error as ChromiumBridgeError {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: error.status)
            } catch {
                updateChromiumStatusIfSameEpoch(epoch: epoch, status: .scriptError)
            }
        }

        guard !Task.isCancelled else { return }

        if let target,
           target.isWhitelisted,
           axMatcher.isTrusted(),
           let fsMatch = axMatcher.findFullscreenMatch(for: target),
           axMatcher.press(fsMatch, target: target) {
            let record = WatcherActionRecord(
                kind: .fullscreenToggled,
                summary: "AX pressed fullscreen in \(target.displayName)",
                shortLabel: "FULLSCRN",
                tier: .tier2AX,
                targetBundleId: target.bundleId,
                timestamp: nowProvider()
            )
            commitR2Result(epoch: epoch, screenStatus: .ready, actionRecord: record)
            return
        }

        guard !Task.isCancelled, canCommitR2(epoch: epoch) else { return }
        hotkeyExecutor.tapHotkey(key: "f", modifiers: [.ctrl, .cmd], clientId: "watcher")
        let record = WatcherActionRecord(
            kind: .fullscreenToggled,
            summary: "Toggled fullscreen (Ctrl+Cmd+F)" + (target.map { " in \($0.displayName)" } ?? ""),
            shortLabel: "FULLSCRN",
            tier: .shortcut,
            targetBundleId: target?.bundleId,
            timestamp: nowProvider()
        )
        commitR2Result(epoch: epoch, actionRecord: record)
    }

    // MARK: - Locked Helpers

    private func canCommitR2(epoch: UInt64) -> Bool {
        lock.withLock {
            epoch == stateEpoch && snapshot.mode != .emergencyStopped
        }
    }

    private func updateChromiumStatusIfSameEpoch(epoch: UInt64, status: ChromiumBridgeStatus) {
        let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            guard epoch == stateEpoch, snapshot.mode != .emergencyStopped, snapshot.chromiumStatus != status else {
                return (snapshot, nil)
            }
            snapshot.chromiumStatus = status
            snapshot.updatedAt = nowProvider()
            return (snapshot, _onStatusChanged)
        }
        callback?(snap)
    }

    private func commitR2Result(
        epoch: UInt64,
        playbackSpeed: Double? = nil,
        isMuted: Bool? = nil,
        chromiumStatus: ChromiumBridgeStatus? = nil,
        screenStatus: ScreenWatcherStatus? = nil,
        actionRecord: WatcherActionRecord? = nil
    ) {
        let (snap, callback) = lock.withLock { () -> (WatcherStatusSnapshot, (@Sendable (WatcherStatusSnapshot) -> Void)?) in
            guard epoch == stateEpoch, snapshot.mode != .emergencyStopped else {
                return (snapshot, nil)
            }
            if let playbackSpeed { snapshot.playbackSpeed = playbackSpeed }
            if let isMuted { snapshot.isMuted = isMuted }
            if let chromiumStatus { snapshot.chromiumStatus = chromiumStatus }
            if let screenStatus { snapshot.screenStatus = screenStatus }
            if let actionRecord { snapshot.lastAction = actionRecord }
            snapshot.updatedAt = nowProvider()
            return (snapshot, _onStatusChanged)
        }
        callback?(snap)
    }

    private func canPerformAutomatedClickLocked(
        signature: String,
        at now: Date,
        config: WatcherConfiguration
    ) -> Bool {
        if let lastClick = lastAutomatedClickAt,
           now.timeIntervalSince(lastClick) < config.postClickCooldownSeconds {
            return false
        }
        return isSignatureEligibleLocked(signature, at: now, config: config)
    }

    private func isSignatureEligibleLocked(
        _ signature: String,
        at now: Date,
        config: WatcherConfiguration
    ) -> Bool {
        if let lastSig = lastClickBySignature[signature],
           now.timeIntervalSince(lastSig) < config.signatureDedupeWindowSeconds {
            return false
        }
        return true
    }

    private func recordAutomatedClickLocked(signature: String, at now: Date) {
        lastAutomatedClickAt = now
        lastClickBySignature[signature] = now
    }

    private func shortLabel(for kind: WatcherActionKind) -> String {
        switch kind {
        case .adFastForward: return "AD 16X"
        case .adSeekFallback: return "AD SEEK"
        case .skipAdClick: return "SKIP AD"
        case .skipIntroClick: return "SKIP INTRO"
        case .skipIntroSeek: return "+\(Int(configuration.skipIntroSeconds))S"
        case .overlayDismissed: return "DISMISS"
        case .nextEpisode: return "NEXT EP"
        case .speedChanged: return "\(snapshot.formattedSpeed)X"
        case .muteToggled: return snapshot.isMuted ? "MUTED" : "AUDIO"
        case .fullscreenToggled: return "FULLSCRN"
        case .blockedNonWhitelisted: return "BLOCKED"
        case .unsupportedControl: return "NO DOM"
        case .emergencyStopped: return "STOPPED"
        }
    }

    private static func formatRate(_ rate: Double) -> String {
        if rate.rounded() == rate {
            return String(Int(rate))
        }
        return String(format: "%.2g", rate)
    }
}
