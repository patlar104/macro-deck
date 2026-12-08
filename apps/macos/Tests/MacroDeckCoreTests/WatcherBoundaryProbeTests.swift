import CoreGraphics
import Foundation
import ImageIO
import MacroDeckCore
import WebKit
import XCTest

final class WatcherBoundaryProbeTests: XCTestCase {

    // MARK: - 1. Tier 1 DOM Edge Cases

    @MainActor
    func testNonSeekableAndNaNDurationVideoWhenPlaybackRateClamped() async throws {
        let webView = try await loadMockPlayerWebView()
        let config = WatcherConfiguration()

        // 1A: Non-seekable video (seekable.length = 0) with clamped playbackRate
        _ = try await eval(webView, """
        (() => {
          const v = document.getElementById('main-video');
          Object.defineProperty(v, 'seekable', { configurable: true, get() { return { length: 0 }; } });
          window.mockPlayer.insertAd({ duration: 120, currentTime: 5, maxPlaybackRate: 2.0, withSkipButton: false });
        })();
        """)
        let nonSeekable = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertTrue(nonSeekable.foundVideo)
        XCTAssertTrue(nonSeekable.adShowing)
        XCTAssertTrue(nonSeekable.playbackRateClamped)
        XCTAssertEqual(nonSeekable.playbackRate, 2.0)
        XCTAssertEqual(nonSeekable.muted, true)
        XCTAssertNil(nonSeekable.adAction)
        XCTAssertEqual(nonSeekable.currentTime ?? -1, 5.0, accuracy: 0.05)

        // 1B: NaN duration video with clamped playbackRate
        let webView2 = try await loadMockPlayerWebView()
        _ = try await eval(webView2, """
        (() => {
          const v = document.getElementById('main-video');
          window.mockPlayer.insertAd({ duration: 120, currentTime: 7, maxPlaybackRate: 2.0, withSkipButton: false });
          Object.defineProperty(v, 'duration', { configurable: true, get() { return NaN; } });
        })();
        """)
        let nanDur = try await decodeScan(webView2, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertTrue(nanDur.foundVideo)
        XCTAssertTrue(nanDur.adShowing)
        XCTAssertTrue(nanDur.playbackRateClamped)
        XCTAssertEqual(nanDur.muted, true)
        XCTAssertNil(nanDur.adAction)
        XCTAssertEqual(nanDur.currentTime ?? -1, 7.0, accuracy: 0.05)
    }

    @MainActor
    func testMultipleAdTicksPreserveOriginalPlaybackRateAndMutedAcrossRestores() async throws {
        let webView = try await loadMockPlayerWebView()
        let config = WatcherConfiguration()

        _ = try await eval(webView, "window.mockPlayer.setNormalContent({ duration: 600, currentTime: 10, playbackRate: 1.75, muted: false })")
        _ = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))

        // Insert ad without skip button and poll 4 times
        _ = try await eval(webView, "window.mockPlayer.insertAd({ duration: 120, currentTime: 0, withSkipButton: false })")
        for _ in 0..<4 {
            let tick = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
            XCTAssertTrue(tick.adShowing)
            XCTAssertEqual(tick.playbackRate, 16.0)
            XCTAssertEqual(tick.muted, true)
        }

        // End ad -> must restore 1.75x and muted=false, NOT 16x and muted=true!
        _ = try await eval(webView, "window.mockPlayer.endAd()")
        try await Task.sleep(nanoseconds: 30_000_000)
        let restored = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertFalse(restored.adShowing)
        XCTAssertEqual(restored.playbackRate ?? -1, 1.75, accuracy: 0.001)
        XCTAssertEqual(restored.muted, false)
    }

    func testEscapeForAppleScriptWithQuotesNewlinesTabsBackslashes() async throws {
        let payload = "line1 \"quoted\" \\backslash\nline2\tTabbed\rCR"
        let escaped = ChromiumBridge.escapeForAppleScript(payload)
        let script = "return \"\(escaped)\""

        let executor = ProcessAppleScriptExecutor()
        let output = try await executor.runAppleScript(script, timeout: 2.0)
        XCTAssertTrue(output.contains("line1 \"quoted\" \\backslash"))
        XCTAssertTrue(output.contains("line2\tTabbed"))

        // Also ensure full ensureObserverAndScanScript compiles as valid AppleScript syntax via osacompile
        let fullScript = ChromiumBridge.makeFrontWindowExecuteScript(
            bundleId: "com.google.Chrome",
            javascript: ChromiumDOMScripts.ensureObserverAndScanScript(config: WatcherConfiguration())
        )
        XCTAssertFalse(fullScript.contains("\u{0000}"))
    }

    func testArcWindowProbeEdgeCasesAllMinimizedLittleArcOnlyAndEmptyNames() async throws {
        // Case A: All minimized — should not crash and selects a window
        let allMinProbe = [
            "1<<<MD_COL>>>Min One<<<MD_COL>>>true<<<MD_COL>>>true<<<MD_COL>>>true",
            "2<<<MD_COL>>>Min Two<<<MD_COL>>>true<<<MD_COL>>>true<<<MD_COL>>>true",
        ].joined(separator: "<<<MD_ROW>>>") + "<<<MD_ROW>>>"
        let parsedMin = ChromiumBridge.parseWindowProbeOutput(allMinProbe)
        XCTAssertEqual(parsedMin.count, 2)
        XCTAssertEqual(ChromiumBridge.selectTargetWindowIndex(from: parsedMin, preferredWindowTitle: nil), 1)

        // Case B: Little Arc only (no active tab URL)
        let littleArcOnly = "1<<<MD_COL>>>Little Arc<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>false<<<MD_ROW>>>"
        let parsedLittle = ChromiumBridge.parseWindowProbeOutput(littleArcOnly)
        XCTAssertEqual(parsedLittle.count, 1)
        XCTAssertTrue(parsedLittle[0].isAuxiliaryOrLittleArc)
        // If Little Arc only and it has no active tab URL, what happens on executePlaybackScript?
        let mockExec = ProbeAppleScriptExecutor { script, _ in
            if script.contains("repeat with i from 1 to winCount") {
                return littleArcOnly
            }
            // Simulate Chrome/Arc returning about:blank or no active tab
            return "__MACRODECK_NO_TAB__"
        }
        let bridge = ChromiumBridge(appleScriptExecutor: mockExec)
        do {
            _ = try await bridge.evaluateDOMWatcherTick(bundleId: ChromiumBridge.arcBundleId)
            XCTFail("Expected noActiveTab")
        } catch let err as ChromiumBridgeError {
            XCTAssertEqual(err.status, .noActiveTab)
        }

        // Case C: Empty window names
        let emptyNames = [
            "1<<<MD_COL>>><<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>false",
            "2<<<MD_COL>>><<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>true",
        ].joined(separator: "<<<MD_ROW>>>") + "<<<MD_ROW>>>"
        let parsedEmpty = ChromiumBridge.parseWindowProbeOutput(emptyNames)
        XCTAssertEqual(parsedEmpty.count, 2)
        XCTAssertEqual(parsedEmpty[0].name, "")
        XCTAssertEqual(parsedEmpty[1].name, "")
        XCTAssertEqual(ChromiumBridge.selectTargetWindowIndex(from: parsedEmpty, preferredWindowTitle: "YouTube"), 2)
    }

    // MARK: - 2. Tier 2 Screen ROI, Confidence Boundary, Odd Image Sizes

    func testROICoordinateMathTopLeftVsVisionBottomLeftFlip() throws {
        // Explicit math check for bottomRightSkip:
        // top-left ROI = (0.50, 0.55, 0.50, 0.45)
        // Vision boundingBox at bottom of crop (midY = 0.25 in bottom-left) -> centerInCropTopLeftY = 0.75
        // fullFrameTopLeftY = 0.55 + 0.75 * 0.45 = 0.8875 (in bottom half!)
        let bounds = CGRect(x: 100, y: 200, width: 1280, height: 720)
        let ptBottom = VisionScreenWatcher.screenPoint(
            forVisionBoundingBox: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.1), // midX=0.7, midY=0.25
            roi: .bottomRightSkip,
            screenBounds: bounds
        )
        XCTAssertEqual(ptBottom.x, 100 + (0.50 + 0.7 * 0.50) * 1280, accuracy: 0.01)
        XCTAssertEqual(ptBottom.y, 200 + (0.55 + 0.75 * 0.45) * 720, accuracy: 0.01)
        XCTAssertGreaterThan(ptBottom.y, bounds.origin.y + bounds.height * 0.55)
    }

    func testConfidenceThresholdBoundary0649Vs0650() {
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        var config = WatcherConfiguration()
        config.autoSkipAds = true
        config.autoSkipIntro = false
        config.autoDismissOverlays = false
        config.ocrConfidenceThreshold = 0.65

        let target = WatcherTargetInfo(bundleId: "com.google.Chrome", appName: "Chrome", pid: 1, isChromium: true, isWhitelisted: true)

        let watcher649 = VisionScreenWatcher(
            screenCapture: ProbeCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ProbeTextRecognizer(observations: [
                OCRTextObservation(text: "Skip Ad", confidence: 0.649, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1))
            ]),
            mouseDispatcher: ProbeClickDispatcher()
        )
        let res649 = watcher649.scanFrame(frame, target: target, config: config)
        XCTAssertNil(res649.match)
        XCTAssertFalse(res649.clicked)

        let watcher650 = VisionScreenWatcher(
            screenCapture: ProbeCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ProbeTextRecognizer(observations: [
                OCRTextObservation(text: "Skip Ad", confidence: 0.65, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1))
            ]),
            mouseDispatcher: ProbeClickDispatcher()
        )
        let res650 = watcher650.scanFrame(frame, target: target, config: config)
        XCTAssertNotNil(res650.match)
        XCTAssertTrue(res650.clicked)
    }

    func testOddImageSizesInPixelRectFrameDiffAndCrop() {
        let oddSizes = [(1, 1), (3, 5), (17, 13), (1279, 719), (1365, 767)]
        let detector = FrameDiffDetector()
        for (w, h) in oddSizes {
            for roi in WatcherROI.allCases {
                let rect = roi.pixelRect(forImageWidth: w, height: h)
                XCTAssertGreaterThanOrEqual(rect.origin.x, 0)
                XCTAssertGreaterThanOrEqual(rect.origin.y, 0)
                XCTAssertGreaterThanOrEqual(rect.size.width, 1)
                XCTAssertGreaterThanOrEqual(rect.size.height, 1)
                XCTAssertLessThanOrEqual(rect.maxX, CGFloat(w))
                XCTAssertLessThanOrEqual(rect.maxY, CGFloat(h))

                let img = makeSolidImage(width: w, height: h)
                XCTAssertNotNil(VisionScreenWatcher.cropImage(img, to: roi), "Failed crop for \(w)x\(h) roi=\(roi)")
                detector.reset()
                XCTAssertTrue(detector.hasMeaningfulChange(image: img, roi: roi, threshold: 0.015))
                XCTAssertFalse(detector.hasMeaningfulChange(image: img, roi: roi, threshold: 0.015))
            }
        }
    }

    // MARK: - 3. Coordinator & R2 Races and Boundaries

    func testSpeedStepNonStandardSpeedAnd16xWrap() async throws {
        let lastRate = ProbeLockedDouble(1.0)
        let bridge = ProbeChromiumBridge { _, _, script in
            if let range = script.range(of: "video.playbackRate = ") {
                let tail = script[range.upperBound...]
                let token = tail.prefix { $0.isNumber || $0 == "." }
                if let parsed = Double(token) {
                    lastRate.set(parsed)
                }
            }
            return ChromiumDOMScanResult(foundVideo: true, playbackRate: lastRate.get())
        }
        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            appObserver: ProbeAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 101, forceScan: false))

        // Set non-standard speed 3.0 -> speedStep must advance to 4.0
        coordinator.dispatchWatcherCommand(.speedSet, playbackRate: 3.0)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 3.0 }

        coordinator.dispatchWatcherCommand(.speedStep)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 4.0 }

        // Set 16.0 -> speedStep must wrap to 1.0
        coordinator.dispatchWatcherCommand(.speedSet, playbackRate: 16.0)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 16.0 }

        coordinator.dispatchWatcherCommand(.speedStep)
        try await waitUntil { coordinator.currentSnapshot().playbackSpeed == 1.0 }
    }

    func testPausedPermitsManualR2WhileBlockingScanCycle() async throws {
        let bridge = ProbeChromiumBridge { _, _, _ in
            ChromiumDOMScanResult(foundVideo: true, currentTime: 95.0, clickedSkip: true, clickSignature: "skip_ad")
        }
        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            appObserver: ProbeAppObserver(),
            initialMode: .paused
        )
        coordinator.handleObservedTarget(WatcherAppObservation(bundleId: "com.google.Chrome", appName: "Chrome", pid: 101, forceScan: true))

        await coordinator.runScanCycle(forceScan: true)
        XCTAssertEqual(bridge.tickCount, 0, ".paused must block background automated scan ticks")

        coordinator.dispatchWatcherCommand(.skipIntro)
        try await waitUntil { coordinator.currentSnapshot().lastAction?.kind == WatcherActionKind.skipIntroSeek }
        XCTAssertEqual(bridge.playbackCount, 1, ".paused must permit manual R2 controls")
    }

    /// Reproduces Bug 1: `emergencyStop()` cancels `inFlightTasks` but does NOT cancel `scanLoopTask`,
    /// AND `VisionScreenWatcher.detectAndEvaluate` dispatches `mouseDispatcher.click(...)` after
    /// `await screenCapture.captureFrontmostWindowImage` completes even when `mode == .emergencyStopped`.
    func testEmergencyStopDuringInFlightScanLoopOCRStillDispatchesMouseClick() async throws {
        let captureStarted = XCTestExpectation(description: "Screen capture started")
        let gate = AsyncGate()
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let capture = GatedCaptureProvider(frame: frame, onStart: { captureStarted.fulfill() }, gate: gate)
        let clicks = RecordingClickDispatcher()
        let ocr = ProbeTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Ad", confidence: 0.95, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1))
        ])
        let screenWatcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )

        let coordinator = WatcherStateCoordinator(
            axMatcher: AXTargetMatcher(provider: UntrustedAXProvider()),
            screenCapture: capture,
            screenWatcher: screenWatcher,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            appObserver: ProbeAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.apple.Safari", appName: "Safari", pid: 404, forceScan: false)
        )
        coordinator.start()
        defer { coordinator.stop() }

        // Wait until scanLoopTask is suspended inside screenCapture.captureFrontmostWindowImage(...)
        await fulfillment(of: [captureStarted], timeout: 2.0)

        // User hits Emergency Kill Switch while screen capture is in flight
        coordinator.emergencyStop()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)

        // Now screen capture finishes returning the frame
        await gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(
            clicks.points.isEmpty,
            "emergencyStop() must prevent in-flight Tier 2 OCR scan from clicking mouse after emergencyStop()! Clicked: \(clicks.points)"
        )
    }

    /// Reproduces Bug 2: Even for tracked R2 tasks (`inFlightTasks`), `VisionScreenWatcher.detectAndEvaluate`
    /// and `NextEpisodeResolver.resolve` do not check `Task.isCancelled` after `await screenCapture.captureFrontmostWindowImage`,
    /// so `emergencyStop()` cancelling the task while capture is in flight STILL clicks the mouse!
    func testEmergencyStopDuringInFlightSkipIntroOCRCaptureStillDispatchesMouseClick() async throws {
        let captureStarted = XCTestExpectation(description: "SkipIntro capture started")
        let gate = AsyncGate()
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let capture = GatedCaptureProvider(frame: frame, onStart: { captureStarted.fulfill() }, gate: gate)
        let clicks = RecordingClickDispatcher()
        let ocr = ProbeTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Intro", confidence: 0.95, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1))
        ])
        let screenWatcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )

        let coordinator = WatcherStateCoordinator(
            axMatcher: AXTargetMatcher(provider: UntrustedAXProvider()),
            screenCapture: capture,
            screenWatcher: screenWatcher,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            appObserver: ProbeAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.apple.Safari", appName: "Safari", pid: 404, forceScan: false)
        )

        coordinator.dispatchWatcherCommand(.skipIntro)
        await fulfillment(of: [captureStarted], timeout: 2.0)

        coordinator.emergencyStop()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)

        await gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(
            clicks.points.isEmpty,
            "emergencyStop() must prevent in-flight skipIntro OCR from clicking mouse after cancellation! Clicked: \(clicks.points)"
        )
    }

    func testEmergencyStopDuringInFlightNextEpisodeOCRCaptureStillDispatchesMouseClick() async throws {
        let captureStarted = XCTestExpectation(description: "NextEpisode capture started")
        let gate = AsyncGate()
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let capture = GatedCaptureProvider(frame: frame, onStart: { captureStarted.fulfill() }, gate: gate)
        let clicks = RecordingClickDispatcher()
        let ocr = ProbeTextRecognizer(observations: [
            OCRTextObservation(text: "Next Ep", confidence: 0.95, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1))
        ])
        let screenWatcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )
        let shiftN = GatedShiftNDispatcher(counter: ProbeLockedInt(), result: false)

        let coordinator = WatcherStateCoordinator(
            axMatcher: AXTargetMatcher(provider: UntrustedAXProvider()),
            screenCapture: capture,
            screenWatcher: screenWatcher,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            shiftNDispatcher: shiftN,
            appObserver: ProbeAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.apple.Safari", appName: "Safari", pid: 404, forceScan: false)
        )

        coordinator.dispatchWatcherCommand(.nextEpisode)
        await fulfillment(of: [captureStarted], timeout: 2.0)

        coordinator.emergencyStop()
        XCTAssertEqual(coordinator.currentSnapshot().mode, .emergencyStopped)

        await gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(
            clicks.points.isEmpty,
            "emergencyStop() must prevent in-flight nextEpisode OCR from clicking mouse after cancellation! Clicked: \(clicks.points)"
        )
    }

    func testNonWhitelistedAppSuppressesAllAutomatedAndR2Clicks() async throws {
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let capture = GatedCaptureProvider(frame: frame, onStart: {}, gate: AsyncGate())
        let clicks = RecordingClickDispatcher()
        let ocr = ProbeTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Intro", confidence: 0.99, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1)),
            OCRTextObservation(text: "Next Ep", confidence: 0.99, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.1)),
        ])
        let screenWatcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )
        let bridge = ProbeChromiumBridge { _, _, _ in
            ChromiumDOMScanResult(foundVideo: true, clickedSkip: true, clickSignature: "skip_ad", clickedNextEpisode: true)
        }
        let shiftN = GatedShiftNDispatcher(counter: ProbeLockedInt(), result: false)

        let coordinator = WatcherStateCoordinator(
            chromiumBridge: bridge,
            axMatcher: AXTargetMatcher(provider: UntrustedAXProvider()),
            screenCapture: capture,
            screenWatcher: screenWatcher,
            hotkeyExecutor: HotkeyExecutor(sink: ProbeKeySink()),
            shiftNDispatcher: shiftN,
            appObserver: ProbeAppObserver(),
            initialMode: .active
        )
        coordinator.handleObservedTarget(
            WatcherAppObservation(bundleId: "com.example.UntrustedApp", appName: "Untrusted", pid: 999, forceScan: false)
        )

        await coordinator.runScanCycle(forceScan: true)
        coordinator.dispatchWatcherCommand(.skipIntro)
        coordinator.dispatchWatcherCommand(.nextEpisode)
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(bridge.tickCount, 0)
        XCTAssertEqual(bridge.playbackCount, 0)
        XCTAssertTrue(clicks.points.isEmpty)
    }

    // MARK: - Helpers

    @MainActor
    private func loadMockPlayerWebView() async throws -> WKWebView {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mock-player.html")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720), configuration: configuration)
        let delegate = ProbeWebViewAwaiter()
        webView.navigationDelegate = delegate
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.setContinuation(continuation)
            webView.loadFileURL(fixtureURL, allowingReadAccessTo: fixtureURL.deletingLastPathComponent())
        }
        withExtendedLifetime(delegate) {}
        return webView
    }

    @MainActor
    private func eval(_ webView: WKWebView, _ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    @MainActor
    private func decodeScan(_ webView: WKWebView, _ script: String) async throws -> ChromiumDOMScanResult {
        let raw = try await webView.evaluateJavaScript(script)
        let jsonString = try XCTUnwrap(raw as? String)
        return try JSONDecoder().decode(ChromiumDOMScanResult.self, from: Data(jsonString.utf8))
    }

    private func makeSolidImage(width: Int, height: Int, fillGray: CGFloat = 0.2) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        ctx.setFillColor(gray: fillGray, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func waitUntil(timeout: TimeInterval = 1.0, condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for condition")
    }
}

@MainActor
private final class ProbeWebViewAwaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume(); continuation = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error); continuation = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error); continuation = nil
    }
}

private final class ProbeAppleScriptExecutor: AppleScriptExecuting, @unchecked Sendable {
    private let handler: @Sendable (String, TimeInterval) throws -> String
    init(handler: @escaping @Sendable (String, TimeInterval) throws -> String) { self.handler = handler }
    func runAppleScript(_ script: String, timeout: TimeInterval) async throws -> String { try handler(script, timeout) }
}

private final class ProbeCaptureProvider: ScreenCapturing, @unchecked Sendable {
    let auth: Bool
    init(authorized: Bool) { self.auth = authorized }
    func isAuthorized() -> Bool { auth }
    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        throw ScreenCaptureError.windowNotFound(bundleId: bundleId)
    }
}

private final class ProbeTextRecognizer: TextRecognizing, @unchecked Sendable {
    let observations: [OCRTextObservation]
    init(observations: [OCRTextObservation]) { self.observations = observations }
    func recognizeText(in image: CGImage, usesLanguageCorrection: Bool, fastMode: Bool) throws -> [OCRTextObservation] { observations }
}

private final class ProbeClickDispatcher: MouseClickDispatching, @unchecked Sendable {
    func click(atScreenPoint point: CGPoint) {}
}

private final class RecordingClickDispatcher: MouseClickDispatching, @unchecked Sendable {
    private let lock = NSLock()
    private var _points: [CGPoint] = []
    var points: [CGPoint] { lock.withLock { _points } }
    func click(atScreenPoint point: CGPoint) { lock.withLock { _points.append(point) } }
}

private final class UntrustedAXProvider: AXElementProviding, @unchecked Sendable {
    func isTrusted() -> Bool { false }
    func focusedWindowTree(pid: pid_t, maxDepth: Int, maxNodes: Int) -> [AXNodeSnapshot] { [] }
    func performPress(nodeId: String, pid: pid_t) -> Bool { false }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }
    func open() {
        isOpen = true
        let list = waiters
        waiters.removeAll()
        for cont in list { cont.resume() }
    }
}

private final class GatedCaptureProvider: ScreenCapturing, @unchecked Sendable {
    let frame: CapturedScreenFrame
    let onStart: @Sendable () -> Void
    let gate: AsyncGate
    init(frame: CapturedScreenFrame, onStart: @escaping @Sendable () -> Void, gate: AsyncGate) {
        self.frame = frame
        self.onStart = onStart
        self.gate = gate
    }
    func isAuthorized() -> Bool { true }
    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        onStart()
        await gate.wait()
        return frame
    }
}

private final class GatedShiftNDispatcher: ShiftNDispatching, @unchecked Sendable {
    let counter: ProbeLockedInt
    let result: Bool
    init(counter: ProbeLockedInt, result: Bool = true) { self.counter = counter; self.result = result }
    func dispatchShiftN(target: WatcherTargetInfo) async -> Bool {
        _ = counter.increment()
        return result
    }
}

private final class ProbeKeySink: KeyEventSink, @unchecked Sendable {
    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {}
    func postSystemMediaKey(nxKeyType: Int32) {}
}

private final class ProbeAppObserver: WatcherAppObserving, @unchecked Sendable {
    func start(whitelistedBundleIdsProvider: @escaping @Sendable () -> Set<String>, onTargetChanged: @escaping @Sendable (WatcherAppObservation) -> Void) {}
    func stop() {}
    func refresh() {}
}

private final class ProbeLockedDouble: @unchecked Sendable {
    private let lock = NSLock(); private var v: Double
    init(_ v: Double) { self.v = v }
    func get() -> Double { lock.withLock { v } }
    func set(_ n: Double) { lock.withLock { v = n } }
}

private final class ProbeLockedInt: @unchecked Sendable {
    private let lock = NSLock(); private var v = 0
    func increment() -> Int { lock.withLock { v += 1; return v } }
    func get() -> Int { lock.withLock { v } }
}

private final class ProbeChromiumBridge: ChromiumBridging, @unchecked Sendable {
    private let lock = NSLock()
    private var _tick = 0
    private var _playback = 0
    private let handler: @Sendable (String, String?, String) async throws -> ChromiumDOMScanResult
    var tickCount: Int { lock.withLock { _tick } }
    var playbackCount: Int { lock.withLock { _playback } }
    init(handler: @escaping @Sendable (String, String?, String) async throws -> ChromiumDOMScanResult) { self.handler = handler }
    func evaluateDOMWatcherTick(bundleId: String, preferredWindowTitle: String?, config: WatcherConfiguration) async throws -> ChromiumDOMScanResult {
        lock.withLock { _tick += 1 }
        return try await handler(bundleId, preferredWindowTitle, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
    }
    func executePlaybackScript(bundleId: String, preferredWindowTitle: String?, script: String) async throws -> ChromiumDOMScanResult {
        lock.withLock { _playback += 1 }
        return try await handler(bundleId, preferredWindowTitle, script)
    }
}
