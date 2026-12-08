import CoreGraphics
import Foundation
import ImageIO
import MacroDeckCore
import Security
import XCTest

final class WatcherCoordinatorTests: XCTestCase {

    // MARK: - 1. NextEpisodeResolver Strict Fallback Order (DOM -> Shift+N -> Vision OCR)

    func testNextEpisodeResolverPrefersDOMAndSkipsLowerTiers() async throws {
        let bridge = MockChromiumBridge { _, _, script in
            XCTAssertTrue(script.contains("next_episode") || script.contains("nextEpisode"))
            return ChromiumDOMScanResult(
                foundVideo: true,
                clickSignature: "next_episode",
                clickedLabel: "Next Ep",
                clickedNextEpisode: true
            )
        }
        let shiftN = MockShiftNDispatcher(result: true)
        let capture = MockScreenCapture(authorized: true)
        let clicks = MockMouseClicks()
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clicks
        )
        let resolver = NextEpisodeResolver(
            chromiumBridge: bridge,
            shiftNDispatcher: shiftN,
            screenCapture: capture,
            screenWatcher: watcher
        )

        let target = WatcherTargetInfo(
            bundleId: "com.google.Chrome",
            appName: "Google Chrome",
            pid: 101,
            windowTitle: "Anime Ep 1",
            isChromium: true,
            isWhitelisted: true
        )
        let res = await resolver.resolve(target: target, config: WatcherConfiguration())
        XCTAssertTrue(res.succeeded)
        XCTAssertEqual(res.tier, .tier1DOM)
        XCTAssertEqual(res.actionRecord?.kind, .nextEpisode)
        XCTAssertEqual(bridge.playbackCallCount, 1)
        XCTAssertEqual(shiftN.callCount, 0)
        XCTAssertEqual(capture.captureCallCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)
    }

    func testNextEpisodeResolverFallsBackToShiftNWhenDOMMisses() async throws {
        let bridge = MockChromiumBridge { _, _, _ in
            ChromiumDOMScanResult(foundVideo: true, clickedNextEpisode: false)
        }
        let shiftN = MockShiftNDispatcher(result: true)
        let capture = MockScreenCapture(authorized: true)
        let clicks = MockMouseClicks()
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clicks
        )
        let resolver = NextEpisodeResolver(
            chromiumBridge: bridge,
            shiftNDispatcher: shiftN,
            screenCapture: capture,
            screenWatcher: watcher
        )

        let target = WatcherTargetInfo(
            bundleId: "com.google.Chrome",
            appName: "Google Chrome",
            pid: 101,
            isChromium: true,
            isWhitelisted: true
        )
        let res = await resolver.resolve(target: target, config: WatcherConfiguration())
        XCTAssertTrue(res.succeeded)
        XCTAssertEqual(res.tier, .shortcut)
        XCTAssertEqual(bridge.playbackCallCount, 1)
        XCTAssertEqual(shiftN.callCount, 1)
        XCTAssertEqual(capture.captureCallCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)
    }

    func testNextEpisodeResolverFallsBackToVisionOCRWhenDOMAndShiftNFail() async throws {
        let image = try loadFixtureImage(named: "next-episode-bottom-right.png")
        let bridge = MockChromiumBridge { _, _, _ in
            throw ChromiumBridgeError.noActiveTab("No active tab")
        }
        let shiftN = MockShiftNDispatcher(result: false)
        let capture = MockScreenCapture(
            authorized: true,
            frame: CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        )
        let clicks = MockMouseClicks()
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clicks
        )
        let resolver = NextEpisodeResolver(
            chromiumBridge: bridge,
            shiftNDispatcher: shiftN,
            screenCapture: capture,
            screenWatcher: watcher
        )

        let target = WatcherTargetInfo(
            bundleId: "com.google.Chrome",
            appName: "Google Chrome",
            pid: 101,
            isChromium: true,
            isWhitelisted: true
        )
        let res = await resolver.resolve(target: target, config: WatcherConfiguration())
        XCTAssertTrue(res.succeeded)
        XCTAssertEqual(res.tier, .tier2OCR)
        XCTAssertEqual(res.actionRecord?.kind, .nextEpisode)
        XCTAssertEqual(bridge.playbackCallCount, 1)
        XCTAssertEqual(shiftN.callCount, 1)
        XCTAssertEqual(capture.captureCallCount, 1)
        XCTAssertEqual(clicks.points.count, 1)
        let clickPoint = try XCTUnwrap(clicks.points.first)
        XCTAssertGreaterThanOrEqual(clickPoint.x, 980)
        XCTAssertLessThanOrEqual(clickPoint.x, 1200)
        XCTAssertGreaterThanOrEqual(clickPoint.y, 580)
        XCTAssertLessThanOrEqual(clickPoint.y, 644)
    }

    func testSystemShiftNDispatcherReturnsFalseImmediatelyWhenUntrusted() async {
        let sink = MockSink()
        let executor = HotkeyExecutor(sink: sink)
        let dispatcher = SystemShiftNDispatcher(
            hotkeyExecutor: executor,
            axTrustedProvider: { false },
            settleNanoseconds: 10_000_000
        )
        let target = WatcherTargetInfo(
            bundleId: "com.google.Chrome",
            appName: "Google Chrome",
            pid: 101,
            windowTitle: "Ep 1",
            isChromium: true,
            isWhitelisted: true
        )
        let result = await dispatcher.dispatchShiftN(target: target)
        XCTAssertFalse(result)
        XCTAssertTrue(sink.keyEvents.isEmpty)
    }

    func testSystemShiftNDispatcherDetectsChromiumURLChangeWhenTrusted() async {
        let sink = MockSink()
        let executor = HotkeyExecutor(sink: sink)
        let callCounter = LockedInt()
        let mockAS = MockAppleScript { _, _ in
            let n = callCounter.incrementAndGet()
            return n == 1 ? "https://example.test/ep1|Episode 1" : "https://example.test/ep2|Episode 2"
        }
        let dispatcher = SystemShiftNDispatcher(
            hotkeyExecutor: executor,
            appleScriptExecutor: mockAS,
            axTrustedProvider: { true },
            settleNanoseconds: 5_000_000
        )
        let target = WatcherTargetInfo(
            bundleId: "com.google.Chrome",
            appName: "Google Chrome",
            pid: 101,
            windowTitle: "Episode 1",
            isChromium: true,
            isWhitelisted: true
        )
        let result = await dispatcher.dispatchShiftN(target: target)
        XCTAssertTrue(result)
        XCTAssertEqual(sink.keyEvents.count, 2) // Shift+N down/up
    }

    // MARK: - 2. R2 Playback Controls (Speed Stepping/Reset, Skip Intro, Mute, Fullscreen)

    func testSpeedSteppingDirectSetResetMuteFullscreenAndSkipIntroOnChromium() async throws {
        let lastRequestedSpeed = LockedDouble(1.0)
        let mutedBox = LockedBool(false)
        let bridge = MockChromiumBridge { _, _, script in
            if script.contains("video.playbackRate =") {
                // Extract assigned rate from script
                if let range = script.range(of: "video.playbackRate = ") {
                    let tail = script[range.upperBound...]
                    let token = tail.prefix { $0.isNumber || $0 == "." }
                    if let parsed = Double(token) {
                        lastRequestedSpeed.set(parsed)
                    }
                }
                return ChromiumDOMScanResult(
                    foundVideo: true,
                    playbackRateClamped: false,
                    playbackRate: lastRequestedSpeed.get()
                )
            }
            if script.contains("video.muted = !Boolean(video.muted)") {
                let next = mutedBox.toggle()
                return ChromiumDOMScanResult(foundVideo: true, muted: next)
            }
            if script.contains("requestFullscreen") {
                return ChromiumDOMScanResult(foundVideo: true, fullscreen: true)
            }
            if script.contains("current = Number.isFinite") {
                return ChromiumDOMScanResult(foundVideo: true, currentTime: 95.0)
            }
            return ChromiumDOMScanResult(foundVideo: true)
        }

        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            hotkeyExecutor: HotkeyExecutor(sink: MockSink()),
            audioController: MockAudio(muted: false),
            appObserver: MockAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Google Chrome", pid: 101, isForceScan: false)
        )

        // Step: 1 -> 2 -> 4 -> 8 -> 16 -> 1 (wraps)
        for expected in [2.0, 4.0, 8.0, 16.0, 1.0] {
            coordinator.dispatchWatcherCommand(.speedStep)
            try await waitUntil { coordinator.currentSnapshot().playbackSpeed == expected }
            XCTAssertEqual(coordinator.currentSnapshot().playbackSpeed, expected)
        }

        // Direct set 8x then 1x reset
        coordinator.dispatchWatcherCommand(.speedSet, playbackRate: 8.0)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 8.0 }
        coordinator.dispatchWatcherCommand(.speedReset)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 1.0 }

        // Mute toggle
        coordinator.dispatchWatcherCommand(.toggleMute)
        try await waitUntil { coordinator.currentSnapshot().isMuted == true }

        // Fullscreen toggle
        coordinator.dispatchWatcherCommand(.toggleFullscreen)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == .fullscreenToggled }

        // Skip Intro (+85s)
        coordinator.dispatchWatcherCommand(.skipIntro)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == .skipIntroSeek }
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .tier1DOM)
    }

    func testNonChromiumFallbacksForMuteFullscreenSkipIntroAndUnsupportedSpeed() async throws {
        let sink = MockSink()
        let audio = MockAudio(muted: false)
        let axProvider = MockAXProvider(trusted: true, nodes: [
            AXNodeSnapshot(id: "fs", role: "AXButton", title: "Enter Full Screen", actions: ["AXPress"])
        ])
        let coordinator = WatcherStateCoordinator(
            axMatcher: AXTargetMatcher(provider: axProvider),
            screenCapture: MockScreenCapture(authorized: false),
            hotkeyExecutor: HotkeyExecutor(sink: sink),
            audioController: audio,
            appObserver: MockAppObserver(),
            initialMode: .paused // Also verifies manual R2 controls remain usable while paused!
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.apple.Safari", appName: "Safari", pid: 202, isForceScan: false)
        )

        // Mute falls back to CoreAudio
        coordinator.dispatchWatcherCommand(.toggleMute)
        try await waitUntil { coordinator.currentSnapshot().isMuted == true }
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .audioFallback)

        // Fullscreen falls back to AX press
        coordinator.dispatchWatcherCommand(.toggleFullscreen)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == .fullscreenToggled }
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .tier2AX)
        XCTAssertEqual(axProvider.pressedIds, ["fs"])

        // Speed step on Safari (non-Chromium, non-IINA/VLC) records unsupportedControl without faking speed
        coordinator.dispatchWatcherCommand(.speedStep)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == .unsupportedControl }
        XCTAssertEqual(coordinator.currentSnapshot().playbackSpeed, 1.0)
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.summary, "Speed requires Chromium DOM")

        // Skip Intro falls back to Right Arrow shortcut
        coordinator.dispatchWatcherCommand(.skipIntro)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == .skipIntroSeek }
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .shortcut)
        XCTAssertTrue(sink.keyEvents.contains(where: { $0.keyCode == KeyCodeMapper.keyCode(for: "right") }))
    }

    // MARK: - 3. Configurable Bundle IDs & Isolated WatcherConfigStore Persistence

    func testWatcherConfigStorePersistenceAndConfigurableBundleIds() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-watcher-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = WatcherConfigStore(storageDirectory: tempDir)
        // Missing file returns defaults
        let defaults = store.load()
        XCTAssertEqual(defaults.chromiumBundleIds, WatcherConfiguration.defaultChromiumBundleIds)
        XCTAssertTrue(defaults.isChromium(bundleId: "com.brave.Browser"))
        XCTAssertTrue(defaults.isChromium(bundleId: "com.microsoft.edgemac"))
        XCTAssertTrue(defaults.isChromium(bundleId: "company.thebrowser.Browser"))

        let custom = WatcherConfiguration(
            chromiumBundleIds: ["com.brave.Browser", "org.chromium.Custom"],
            whitelistedTargetBundleIds: ["com.brave.Browser", "org.chromium.Custom"]
        )
        let coordinator = WatcherStateCoordinator(
            configStore: store,
            appObserver: MockAppObserver()
        )
        try coordinator.updateConfiguration(custom)

        // Reload in a fresh store & coordinator
        let reloadedStore = WatcherConfigStore(storageDirectory: tempDir)
        let reloadedCoordinator = WatcherStateCoordinator(
            configStore: reloadedStore,
            appObserver: MockAppObserver()
        )
        XCTAssertEqual(reloadedCoordinator.currentConfiguration(), custom)

        reloadedCoordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "org.chromium.Custom", appName: "Custom Chromium", pid: 303, isForceScan: false)
        )
        XCTAssertEqual(reloadedCoordinator.currentSnapshot().activeTarget?.isChromium, true)
        XCTAssertEqual(reloadedCoordinator.currentSnapshot().activeTarget?.isWhitelisted, true)

        reloadedCoordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 304, isForceScan: false)
        )
        XCTAssertEqual(reloadedCoordinator.currentSnapshot().activeTarget?.isChromium, false)
        XCTAssertEqual(reloadedCoordinator.currentSnapshot().activeTarget?.isWhitelisted, false)
    }

    // MARK: - 4. Whitelisted-Target Click Restriction

    func testNonWhitelistedAppNeverReceivesAutomatedTier1OrTier2Clicks() async throws {
        let image = try loadFixtureImage(named: "skip-ad-bottom-right.png")
        let bridge = MockChromiumBridge { _, _, _ in
            ChromiumDOMScanResult(foundVideo: true, clickedSkip: true, clickSignature: "skip_ad")
        }
        let axProvider = MockAXProvider(trusted: true, nodes: [
            AXNodeSnapshot(id: "skip", role: "AXButton", title: "Skip Ad", actions: ["AXPress"])
        ])
        let capture = MockScreenCapture(
            authorized: true,
            frame: CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        )
        let clicks = MockMouseClicks()
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clicks
        )

        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            axMatcher: AXTargetMatcher(provider: axProvider),
            screenCapture: capture,
            screenWatcher: watcher,
            appObserver: MockAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.apple.TextEdit", appName: "TextEdit", pid: 404, isForceScan: false)
        )

        await coordinator.runScanCycle(forceScan: true)

        XCTAssertEqual(bridge.tickCallCount, 0)
        XCTAssertTrue(axProvider.pressedIds.isEmpty)
        XCTAssertEqual(capture.captureCallCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)
        XCTAssertNil(coordinator.currentSnapshot().lastAction)
    }

    // MARK: - 5. Cross-Tier Non-Duplication & Cooldown/Dedupe Suppression

    func testCrossTierNonDuplicationAndCooldownDedupeWindows() async throws {
        let image = try loadFixtureImage(named: "skip-ad-bottom-right.png")
        let clock = TestClock(now: Date(timeIntervalSince1970: 1_750_000_000))

        let tickCounter = LockedInt()
        let bridge = MockChromiumBridge { _, _, _ in
            let n = tickCounter.incrementAndGet()
            if n == 1 {
                return ChromiumDOMScanResult(
                    foundVideo: true,
                    clickedSkip: true,
                    clickSignature: "skip_ad",
                    clickedLabel: "Skip Ad"
                )
            }
            return ChromiumDOMScanResult(foundVideo: true, clickedSkip: false)
        }
        let axProvider = MockAXProvider(trusted: true, nodes: [
            AXNodeSnapshot(id: "ax-skip", role: "AXButton", title: "Skip Ad", actions: ["AXPress"])
        ])
        let capture = MockScreenCapture(
            authorized: true,
            frame: CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        )
        let clicks = MockMouseClicks()
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clicks
        )

        let config = WatcherConfiguration(
            postClickCooldownSeconds: 0.75,
            signatureDedupeWindowSeconds: 2.0
        )
        let coordinator = WatcherStateCoordinator(
            configuration: config,
            chromiumBridge: bridge,
            axMatcher: AXTargetMatcher(provider: axProvider),
            screenCapture: capture,
            screenWatcher: watcher,
            appObserver: MockAppObserver(),
            initialMode: .active,
            nowProvider: { clock.now }
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 505, isForceScan: false)
        )

        // Cycle 1 (t = 0.0): Tier 1 clicks "skip_ad" -> Tier 2 must NOT run on this cycle
        await coordinator.runScanCycle(forceScan: true)
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .tier1DOM)
        XCTAssertTrue(axProvider.pressedIds.isEmpty)
        XCTAssertEqual(capture.captureCallCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)

        // Cycle 2 (t = 0.4): Inside postClickCooldownSeconds (0.75s) -> Tier 2 suppressed
        clock.advance(by: 0.4)
        await coordinator.runScanCycle(forceScan: true)
        XCTAssertTrue(axProvider.pressedIds.isEmpty)
        XCTAssertEqual(capture.captureCallCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)

        // Cycle 3 (t = 1.0): Past cooldown (1.0 >= 0.75) but inside signatureDedupeWindowSeconds (2.0s) for "skip_ad"
        clock.advance(by: 0.6)
        await coordinator.runScanCycle(forceScan: true)
        XCTAssertTrue(axProvider.pressedIds.isEmpty)
        XCTAssertTrue(clicks.points.isEmpty)

        // Cycle 4 (t = 2.5): Past signatureDedupeWindowSeconds (2.5 >= 2.0) -> Tier 2 AX can press "skip_ad"
        clock.advance(by: 1.5)
        await coordinator.runScanCycle(forceScan: true)
        XCTAssertEqual(axProvider.pressedIds, ["ax-skip"])
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.tier, .tier2AX)
    }

    // MARK: - 6. Instant Emergency Kill Switch

    func testEmergencyStopCancelsInFlightTasksReleasesHeldKeysAndBlocksUntilResume() async throws {
        let sink = MockSink()
        let executor = HotkeyExecutor(sink: sink)
        executor.holdModifiers([.shift, .cmd], clientId: "client-1")
        XCTAssertFalse(executor.heldKeyCodes(for: "client-1").isEmpty)

        let bridgeStarted = XCTestExpectation(description: "Bridge call started")
        let bridgeCancelled = XCTestExpectation(description: "Bridge call cancelled")
        let bridge = MockChromiumBridge { _, _, _ in
            bridgeStarted.fulfill()
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                bridgeCancelled.fulfill()
                throw error
            }
            return ChromiumDOMScanResult(foundVideo: true, clickedNextEpisode: true)
        }

        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            hotkeyExecutor: executor,
            appObserver: MockAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 606, isForceScan: false)
        )

        // Start a slow async R2 command
        coordinator.dispatchWatcherCommand(.nextEpisode)
        await fulfillment(of: [bridgeStarted], timeout: 1.0)

        // Hit Emergency Kill Switch synchronously
        coordinator.emergencyStop()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)
        XCTAssertEqual(coordinator.currentSnapshot().lastAction?.kind, .emergencyStopped)
        XCTAssertTrue(executor.heldKeyCodes(for: "client-1").isEmpty, "Held keys must be released on emergencyStop")
        await fulfillment(of: [bridgeCancelled], timeout: 1.0)

        // Emergency stop is idempotent and blocks all R2 actions until resume()
        coordinator.emergencyStop()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)

        let callsBefore = bridge.playbackCallCount
        coordinator.dispatchWatcherCommand(.speedSet, playbackRate: 4.0)
        coordinator.dispatchWatcherCommand(.skipIntro)
        coordinator.dispatchWatcherCommand(.toggleMute)
        coordinator.dispatchWatcherCommand(.toggleFullscreen)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(bridge.playbackCallCount, callsBefore)
        XCTAssertEqual(coordinator.currentSnapshot().playbackSpeed, 1.0)
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)

        // Explicit resume unlocks commands again
        coordinator.resume()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .active)
    }

    func testTier1StateChangeNotifiesOnStatusChangedWithoutSkipClickAndResumeRestartsScanLoop() async throws {
        let bridge = MockChromiumBridge { _, _, _ in
            ChromiumDOMScanResult(foundVideo: true, playbackRate: 2.0, muted: true, clickedSkip: false)
        }
        let notifications = LockedSnapshotList()
        let coordinator = WatcherStateCoordinator(
            configuration: WatcherConfiguration(scanIntervalSeconds: 0.25),
            chromiumBridge: bridge,
            axMatcher: AXTargetMatcher(provider: MockAXProvider(trusted: false, nodes: [])),
            screenCapture: MockScreenCapture(authorized: false),
            appObserver: MockAppObserver(),
            initialMode: .active
        )
        coordinator.onStatusChanged = { snapshot in
            notifications.append(snapshot)
        }
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 808, isForceScan: false)
        )

        // Tier 1 scan updates chromiumStatus, playbackSpeed, and isMuted -> must invoke onStatusChanged
        await coordinator.runScanCycle(forceScan: true)
        try await waitUntil {
            notifications.all().contains {
                $0.chromiumStatus == .ready && $0.playbackSpeed == 2.0 && $0.isMuted == true
            }
        }

        // Start scan loop, emergencyStop cancels it, and resume() restarts background scanning
        coordinator.start()
        defer { coordinator.stop() }
        coordinator.emergencyStop()
        let ticksAtStop = bridge.tickCallCount
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(bridge.tickCallCount, ticksAtStop)

        coordinator.resume()
        try await waitUntil(timeout: 1.5) { bridge.tickCallCount > ticksAtStop }
    }

    // MARK: - 7. End-to-End MacroDeckCoordinator + Loopback wss:// Integration

    @MainActor
    func testLoopbackMacroDeckCoordinatorWatcherStatePatchAndKillSwitch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-watcher-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures", isDirectory: true)

        let speedBox = LockedDouble(1.0)
        let bridge = MockChromiumBridge { _, _, script in
            if script.contains("video.playbackRate = 4") {
                speedBox.set(4.0)
                return ChromiumDOMScanResult(foundVideo: true, playbackRate: 4.0)
            }
            return ChromiumDOMScanResult(foundVideo: true)
        }
        let sink = MockSink()
        let watcher = WatcherStateCoordinator(
            configStore: WatcherConfigStore(storageDirectory: tempDir),
            chromiumBridge: bridge,
            hotkeyExecutor: HotkeyExecutor(sink: sink),
            audioController: MockAudio(muted: false),
            appObserver: MockAppObserver(),
            initialMode: .paused
        )
        watcher.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Google Chrome", pid: 707, isForceScan: false)
        )

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            fixturesDirectory: fixturesDir,
            hostName: "WatcherE2EMac",
            watcherCoordinator: watcher,
            startBackgroundWatchers: false
        )

        await coordinator.start(port: 0)
        XCTAssertTrue(coordinator.isServerRunning, "Coordinator failed to start: \(coordinator.serverError ?? "unknown")")
        defer { Task { await coordinator.stop() } }

        coordinator.selectProfile(id: "media-watcher", pin: true)

        let pairingPayload = await coordinator.generatePairingPayload()
        let code = pairingPayload.code.code
        let sessionDelegate = PinnedFingerprintDelegate(expectedFingerprintHex: coordinator.tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let task = session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(coordinator.listeningPort)")!)
        task.resume()

        // Pair over pinned wss://
        let pairMsg = AuthPairMessage(
            clientId: "watcher-e2e-phone",
            deviceName: "Watcher iPhone",
            platform: .ios,
            pairingCode: code
        )
        try await task.send(.string(String(decoding: try JSONEncoder().encode(pairMsg), as: UTF8.self)))

        let pairedFrame = try await Self.receiveTextMessage(from: task)
        let paired = try JSONDecoder().decode(AuthPairedMessage.self, from: Data(pairedFrame.utf8))
        XCTAssertFalse(paired.deviceToken.isEmpty)

        // Receive initial profile.activate (with clientSanitized bindings stripped & watcher initialState)
        let activateFrame = try await Self.receiveTextMessage(from: task)
        let activate = try JSONDecoder().decode(ProfileActivateMessage.self, from: Data(activateFrame.utf8))
        XCTAssertEqual(activate.profile.id, "media-watcher")
        XCTAssertTrue(activate.profile.widgets.allSatisfy { $0.bindings == nil })
        XCTAssertEqual(activate.initialState?["btn-watcher-status"]?.label, "PAUSED")

        // 1. Toggle Pause -> ACTIVE state.patch
        try await Self.sendControlEvent(ControlEventMessage(widgetId: "btn-watcher-status", event: .press), over: task)
        let activePatch = try await Self.receiveStatePatch(from: task) { patch in
            patch.updates["btn-watcher-status"]?.label == "ACTIVE"
        }
        XCTAssertEqual(activePatch.updates["btn-watcher-status"]?.active, true)
        XCTAssertEqual(coordinator.watcherStatus.mode, .active)

        // 2. Speed 4x -> 4X state.patch
        try await Self.sendControlEvent(ControlEventMessage(widgetId: "btn-speed-4x", event: .press), over: task)
        let speedPatch = try await Self.receiveStatePatch(from: task) { patch in
            patch.updates["btn-speed-step"]?.label == "4X"
        }
        XCTAssertEqual(speedPatch.updates["btn-speed-step"]?.value, 4.0)

        // 3. Emergency Kill Switch -> STOPPED state.patch
        try await Self.sendControlEvent(ControlEventMessage(widgetId: "btn-watcher-kill", event: .press), over: task)
        let killPatch = try await Self.receiveStatePatch(from: task) { patch in
            patch.updates["btn-watcher-kill"]?.active == true
                && patch.updates["btn-watcher-status"]?.label == "STOPPED"
        }
        XCTAssertEqual(killPatch.updates["btn-watcher-kill"]?.label, "STOPPED")
        XCTAssertEqual(coordinator.watcherStatus.mode, .emergencyStopped)

        task.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - Helpers

    private func loadFixtureImage(named filename: String) throws -> CGImage {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent(filename)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "WatcherCoordinatorTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing fixture image \(url.path)"
            ])
        }
        return image
    }

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for condition")
    }

    private static func sendControlEvent(_ event: ControlEventMessage, over task: URLSessionWebSocketTask) async throws {
        let data = try JSONEncoder().encode(event)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func receiveTextMessage(from task: URLSessionWebSocketTask) async throws -> String {
        let message = try await task.receive()
        guard case .string(let text) = message else {
            throw NSError(domain: "WatcherCoordinatorTests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Expected text frame"
            ])
        }
        return text
    }

    private static func receiveStatePatch(
        from task: URLSessionWebSocketTask,
        matching predicate: @Sendable (StatePatchMessage) -> Bool
    ) async throws -> StatePatchMessage {
        for _ in 0..<8 {
            let text = try await receiveTextMessage(from: task)
            if let patch = try? JSONDecoder().decode(StatePatchMessage.self, from: Data(text.utf8)),
               patch.type == "state.patch",
               predicate(patch) {
                return patch
            }
        }
        throw NSError(domain: "WatcherCoordinatorTests", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Did not receive matching state.patch"
        ])
    }
}

private extension WatcherAppObservation {
    init(bundleId: String, appName: String, pid: Int32, isForceScan: Bool) {
        self.init(bundleId: bundleId, appName: appName, pid: pid, windowTitle: nil, forceScan: isForceScan)
    }
}

// MARK: - Test Doubles

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    var now: Date { lock.withLock { _now } }
    init(now: Date) { self._now = now }
    func advance(by seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func incrementAndGet() -> Int { lock.withLock { value += 1; return value } }
}

private final class LockedDouble: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double
    init(_ value: Double) { self.value = value }
    func get() -> Double { lock.withLock { value } }
    func set(_ next: Double) { lock.withLock { value = next } }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func toggle() -> Bool { lock.withLock { value.toggle(); return value } }
}

private final class LockedSnapshotList: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [WatcherStatusSnapshot] = []
    func append(_ item: WatcherStatusSnapshot) { lock.withLock { items.append(item) } }
    func all() -> [WatcherStatusSnapshot] { lock.withLock { items } }
}

private final class MockSink: KeyEventSink, @unchecked Sendable {
    struct Event { let keyCode: CGKeyCode; let isKeyDown: Bool; let flags: CGEventFlags }
    private let lock = NSLock()
    private var _events: [Event] = []
    var keyEvents: [Event] { lock.withLock { _events } }
    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {
        lock.withLock { _events.append(Event(keyCode: keyCode, isKeyDown: isKeyDown, flags: flags)) }
    }
    func postSystemMediaKey(nxKeyType: Int32) {}
}

private final class MockAudio: SystemAudioControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var volume = 0.5
    private var muted: Bool
    init(muted: Bool) { self.muted = muted }
    func currentVolume() -> Double { lock.withLock { volume } }
    func isMuted() -> Bool { lock.withLock { muted } }
    func setVolume(_ value: Double) { lock.withLock { volume = value } }
    func adjustVolume(delta: Double) { lock.withLock { volume = min(max(volume + delta, 0), 1) } }
    func toggleMute() -> Bool { lock.withLock { muted.toggle(); return muted } }
}

private final class MockAppleScript: AppleScriptExecuting, @unchecked Sendable {
    private let handler: @Sendable (String, TimeInterval) async throws -> String
    init(handler: @escaping @Sendable (String, TimeInterval) async throws -> String) { self.handler = handler }
    func runAppleScript(_ script: String, timeout: TimeInterval) async throws -> String {
        try await handler(script, timeout)
    }
}

private final class MockChromiumBridge: ChromiumBridging, @unchecked Sendable {
    private let lock = NSLock()
    private var _tickCount = 0
    private var _playbackCount = 0
    private let handler: @Sendable (String, String?, String) async throws -> ChromiumDOMScanResult

    var tickCallCount: Int { lock.withLock { _tickCount } }
    var playbackCallCount: Int { lock.withLock { _playbackCount } }

    init(handler: @escaping @Sendable (String, String?, String) async throws -> ChromiumDOMScanResult) {
        self.handler = handler
    }

    func evaluateDOMWatcherTick(
        bundleId: String,
        preferredWindowTitle: String?,
        config: WatcherConfiguration
    ) async throws -> ChromiumDOMScanResult {
        lock.withLock { _tickCount += 1 }
        return try await handler(bundleId, preferredWindowTitle, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
    }

    func executePlaybackScript(
        bundleId: String,
        preferredWindowTitle: String?,
        script: String
    ) async throws -> ChromiumDOMScanResult {
        lock.withLock { _playbackCount += 1 }
        return try await handler(bundleId, preferredWindowTitle, script)
    }
}

private final class MockShiftNDispatcher: ShiftNDispatching, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private let result: Bool
    var callCount: Int { lock.withLock { _callCount } }
    init(result: Bool) { self.result = result }
    func dispatchShiftN(target: WatcherTargetInfo) async -> Bool {
        lock.withLock { _callCount += 1 }
        return result
    }
}

private final class MockScreenCapture: ScreenCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private let authorized: Bool
    private let frame: CapturedScreenFrame?
    private var _captureCount = 0
    var captureCallCount: Int { lock.withLock { _captureCount } }

    init(authorized: Bool, frame: CapturedScreenFrame? = nil) {
        self.authorized = authorized
        self.frame = frame
    }

    func isAuthorized() -> Bool { authorized }

    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        lock.withLock { _captureCount += 1 }
        guard authorized else { throw ScreenCaptureError.permissionDenied }
        guard let frame else { throw ScreenCaptureError.windowNotFound(bundleId: bundleId) }
        return frame
    }
}

private final class MockMouseClicks: MouseClickDispatching, @unchecked Sendable {
    private let lock = NSLock()
    private var _points: [CGPoint] = []
    var points: [CGPoint] { lock.withLock { _points } }
    func click(atScreenPoint point: CGPoint) { lock.withLock { _points.append(point) } }
}

private final class MockAXProvider: AXElementProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let trusted: Bool
    private let nodes: [AXNodeSnapshot]
    private var _pressed: [String] = []
    var pressedIds: [String] { lock.withLock { _pressed } }
    init(trusted: Bool, nodes: [AXNodeSnapshot]) {
        self.trusted = trusted
        self.nodes = nodes
    }
    func isTrusted() -> Bool { trusted }
    func focusedWindowTree(pid: pid_t, maxDepth: Int, maxNodes: Int) -> [AXNodeSnapshot] { Array(nodes.prefix(maxNodes)) }
    func performPress(nodeId: String, pid: pid_t) -> Bool {
        lock.withLock { _pressed.append(nodeId) }
        return true
    }
}

private final class MockAppObserver: WatcherAppObserving, @unchecked Sendable {
    func start(
        whitelistedBundleIdsProvider: @escaping @Sendable () -> Set<String>,
        onTargetChanged: @escaping @Sendable (WatcherAppObservation) -> Void
    ) {}
    func stop() {}
    func refresh() {}
}

private final class PinnedFingerprintDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    let expectedFingerprintHex: String
    init(expectedFingerprintHex: String) {
        self.expectedFingerprintHex = expectedFingerprintHex.lowercased()
    }
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let actual = X509CertificateBuilder.sha256FingerprintHex(of: der)
        if actual == expectedFingerprintHex {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
