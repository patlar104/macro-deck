import CoreGraphics
import Foundation
import ImageIO
import MacroDeckCore
import XCTest

final class ScreenWatcherTests: XCTestCase {

    // MARK: - Helpers

    private func loadFixtureImage(named filename: String) throws -> CGImage {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent(filename)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "ScreenWatcherTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to load fixture image at \(url.path)"
            ])
        }
        return image
    }

    private func makeSolidImage(
        width: Int = 320,
        height: Int = 180,
        fillGray: CGFloat = 0.1,
        highlightRectTopLeft: CGRect? = nil,
        highlightGray: CGFloat = 0.9
    ) -> CGImage {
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
        if let rect = highlightRectTopLeft {
            // Convert top-left rect to CGContext bottom-left coordinates
            let blRect = CGRect(
                x: rect.origin.x,
                y: CGFloat(height) - rect.origin.y - rect.height,
                width: rect.width,
                height: rect.height
            )
            ctx.setFillColor(gray: highlightGray, alpha: 1.0)
            ctx.fill(blRect)
        }
        return ctx.makeImage()!
    }

    private func whitelistedTarget(bundleId: String = "com.google.Chrome", pid: pid_t = 4242) -> WatcherTargetInfo {
        WatcherTargetInfo(
            bundleId: bundleId,
            appName: "Google Chrome",
            pid: pid,
            windowTitle: "Video Player",
            isChromium: true,
            isWhitelisted: true
        )
    }

    private func nonWhitelistedTarget(bundleId: String = "com.example.OtherApp", pid: pid_t = 9001) -> WatcherTargetInfo {
        WatcherTargetInfo(
            bundleId: bundleId,
            appName: "Other App",
            pid: pid,
            windowTitle: "Window",
            isChromium: false,
            isWhitelisted: false
        )
    }

    // MARK: - 1. Real Vision OCR on Synthetic PNG Fixtures & ROI Cropping

    func testRealVisionOCRDetectsSkipAdAndIgnoresBottomCenterSubtitleDistractor() throws {
        let image = try loadFixtureImage(named: "skip-ad-bottom-right.png")
        XCTAssertEqual(image.width, 1280)
        XCTAssertEqual(image.height, 720)

        let recognizer = VisionTextRecognizer()
        let cropped = try XCTUnwrap(VisionScreenWatcher.cropImage(image, to: .bottomRightSkip))
        let rawObservations = try recognizer.recognizeText(in: cropped, usesLanguageCorrection: false, fastMode: false)
        let texts = rawObservations.map { $0.text.lowercased() }

        XCTAssertTrue(texts.contains(where: { $0.contains("skip ad") }), "Expected Skip Ad in bottom-right ROI, got \(texts)")
        XCTAssertFalse(texts.contains(where: { $0.contains("subtitle") }), "ROI crop must exclude bottom-center subtitle distractor, got \(texts)")

        let clickRecorder = MockMouseClickDispatcher()
        let capture = MockScreenCaptureProvider(
            authorized: true,
            frame: CapturedScreenFrame(
                image: image,
                screenBounds: CGRect(x: 100, y: 80, width: 1280, height: 720),
                backingScale: 1.0
            )
        )
        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: recognizer,
            mouseDispatcher: clickRecorder
        )

        let result = watcher.scanFrame(
            CapturedScreenFrame(image: image, screenBounds: CGRect(x: 100, y: 80, width: 1280, height: 720)),
            target: whitelistedTarget(),
            config: WatcherConfiguration()
        )

        XCTAssertEqual(result.status, .ready)
        XCTAssertTrue(result.clicked)
        XCTAssertEqual(result.match?.kind, .skipAd)
        XCTAssertEqual(result.match?.signature, "skip_ad")
        XCTAssertEqual(result.actionRecord?.kind, .skipAdClick)
        XCTAssertEqual(clickRecorder.clickedPoints.count, 1)

        // Button drawn at image rect (980, 580, 220, 64) + screenBounds origin (100, 80)
        let point = try XCTUnwrap(clickRecorder.clickedPoints.first)
        XCTAssertGreaterThanOrEqual(point.x, 1080)
        XCTAssertLessThanOrEqual(point.x, 1300)
        XCTAssertGreaterThanOrEqual(point.y, 660)
        XCTAssertLessThanOrEqual(point.y, 724)
    }

    func testRealVisionOCRDetectsCenterModalDismissOverlay() throws {
        let image = try loadFixtureImage(named: "center-modal-overlay.png")
        let clickRecorder = MockMouseClickDispatcher()
        let watcher = VisionScreenWatcher(
            screenCapture: MockScreenCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clickRecorder
        )

        var config = WatcherConfiguration()
        config.autoSkipAds = false
        config.autoSkipIntro = false
        config.autoDismissOverlays = true

        let screenBounds = CGRect(x: 200, y: 100, width: 1280, height: 720)
        let result = watcher.scanFrame(
            CapturedScreenFrame(image: image, screenBounds: screenBounds),
            target: whitelistedTarget(),
            config: config
        )

        XCTAssertEqual(result.status, .ready)
        XCTAssertTrue(result.clicked)
        XCTAssertEqual(result.match?.kind, .dismissOverlay)
        XCTAssertEqual(result.match?.signature, "dismiss_overlay")
        XCTAssertEqual(result.match?.roi, .centerModal)
        XCTAssertEqual(result.actionRecord?.kind, .overlayDismissed)
        XCTAssertEqual(clickRecorder.clickedPoints.count, 1)

        // Dismiss button drawn at image rect (520, 380, 240, 64) + screenBounds origin (200, 100)
        let point = try XCTUnwrap(clickRecorder.clickedPoints.first)
        XCTAssertGreaterThanOrEqual(point.x, 720)
        XCTAssertLessThanOrEqual(point.x, 960)
        XCTAssertGreaterThanOrEqual(point.y, 480)
        XCTAssertLessThanOrEqual(point.y, 544)
    }

    func testRealVisionOCRFindNextEpisodeTarget() throws {
        let image = try loadFixtureImage(named: "next-episode-bottom-right.png")
        let clickRecorder = MockMouseClickDispatcher()
        let watcher = VisionScreenWatcher(
            screenCapture: MockScreenCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: VisionTextRecognizer(),
            mouseDispatcher: clickRecorder
        )

        let screenBounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let match = watcher.findNextEpisodeTarget(
            frame: CapturedScreenFrame(image: image, screenBounds: screenBounds),
            config: WatcherConfiguration()
        )

        let unwrapped = try XCTUnwrap(match)
        XCTAssertEqual(unwrapped.kind, .nextEpisode)
        XCTAssertEqual(unwrapped.signature, "next_episode")
        XCTAssertEqual(unwrapped.roi, .bottomRightSkip)
        // Next Ep button drawn at (980, 580, 220, 64)
        XCTAssertGreaterThanOrEqual(unwrapped.screenPoint.x, 980)
        XCTAssertLessThanOrEqual(unwrapped.screenPoint.x, 1200)
        XCTAssertGreaterThanOrEqual(unwrapped.screenPoint.y, 580)
        XCTAssertLessThanOrEqual(unwrapped.screenPoint.y, 644)
        XCTAssertTrue(clickRecorder.clickedPoints.isEmpty, "findNextEpisodeTarget should only locate the target")
    }

    // MARK: - 2. Confidence Threshold Filtering

    func testOCRConfidenceThresholdRejectsBelowThresholdAndAcceptsAtOrAbove() {
        let image = makeSolidImage()
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))

        var config = WatcherConfiguration()
        config.autoSkipAds = true
        config.autoSkipIntro = false
        config.autoDismissOverlays = false
        config.ocrConfidenceThreshold = 0.65

        let lowConfidenceOCR = MockTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Ad", confidence: 0.64, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.3, height: 0.1))
        ])
        let lowClicks = MockMouseClickDispatcher()
        let lowWatcher = VisionScreenWatcher(
            screenCapture: MockScreenCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: lowConfidenceOCR,
            mouseDispatcher: lowClicks
        )

        let rejected = lowWatcher.scanFrame(frame, target: whitelistedTarget(), config: config)
        XCTAssertNil(rejected.match)
        XCTAssertFalse(rejected.clicked)
        XCTAssertTrue(lowClicks.clickedPoints.isEmpty)

        let exactConfidenceOCR = MockTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Ad", confidence: 0.65, normalizedBoundingBox: CGRect(x: 0.5, y: 0.2, width: 0.3, height: 0.1))
        ])
        let exactClicks = MockMouseClickDispatcher()
        let exactWatcher = VisionScreenWatcher(
            screenCapture: MockScreenCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: exactConfidenceOCR,
            mouseDispatcher: exactClicks
        )

        let accepted = exactWatcher.scanFrame(frame, target: whitelistedTarget(), config: config)
        XCTAssertEqual(accepted.match?.kind, .skipAd)
        XCTAssertTrue(accepted.clicked)
        XCTAssertEqual(exactClicks.clickedPoints.count, 1)
    }

    // MARK: - 3. FrameDiffDetector & Force Scan

    func testFrameDiffDetectorDetectsROIChangesAndIgnoresOutsideChanges() {
        let detector = FrameDiffDetector()
        let base = makeSolidImage(width: 320, height: 180, fillGray: 0.1)

        // First frame always triggers
        XCTAssertTrue(detector.hasMeaningfulChange(image: base, roi: .bottomRightSkip, threshold: 0.015))
        // Identical second frame suppressed
        XCTAssertFalse(detector.hasMeaningfulChange(image: base, roi: .bottomRightSkip, threshold: 0.015))

        // Change strictly outside bottomRightSkip (top-left quarter)
        let outsideChange = makeSolidImage(
            width: 320,
            height: 180,
            fillGray: 0.1,
            highlightRectTopLeft: CGRect(x: 0, y: 0, width: 120, height: 80),
            highlightGray: 1.0
        )
        XCTAssertFalse(detector.hasMeaningfulChange(image: outsideChange, roi: .bottomRightSkip, threshold: 0.015))

        // Change inside bottomRightSkip (x >= 160, y >= 99)
        let insideChange = makeSolidImage(
            width: 320,
            height: 180,
            fillGray: 0.1,
            highlightRectTopLeft: CGRect(x: 200, y: 120, width: 100, height: 50),
            highlightGray: 1.0
        )
        XCTAssertTrue(detector.hasMeaningfulChange(image: insideChange, roi: .bottomRightSkip, threshold: 0.015))

        // Same frame again is suppressed until reset()
        XCTAssertFalse(detector.hasMeaningfulChange(image: insideChange, roi: .bottomRightSkip, threshold: 0.015))
        detector.reset()
        XCTAssertTrue(detector.hasMeaningfulChange(image: insideChange, roi: .bottomRightSkip, threshold: 0.015))
    }

    func testFrameDiffSuppressesRedundantOCRAndForceScanBypassesDiff() async {
        let image = makeSolidImage()
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let ocr = MockTextRecognizer(observations: [])
        let capture = MockScreenCaptureProvider(authorized: true, frame: frame)
        let clicks = MockMouseClickDispatcher()

        let watcher = VisionScreenWatcher(
            screenCapture: capture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )

        var config = WatcherConfiguration()
        config.autoSkipAds = true
        config.autoSkipIntro = false
        config.autoDismissOverlays = false

        let first = await watcher.detectAndEvaluate(target: whitelistedTarget(), config: config, forceScan: false)
        XCTAssertTrue(first.ocrInvoked)
        XCTAssertFalse(first.skippedByFrameDiff)
        XCTAssertEqual(ocr.callCount, 1)

        // Second scan on identical frame skips OCR
        let second = await watcher.detectAndEvaluate(target: whitelistedTarget(), config: config, forceScan: false)
        XCTAssertFalse(second.ocrInvoked)
        XCTAssertTrue(second.skippedByFrameDiff)
        XCTAssertEqual(ocr.callCount, 1)

        // forceScan: true bypasses frame diff and invokes OCR
        let forced = await watcher.detectAndEvaluate(target: whitelistedTarget(), config: config, forceScan: true)
        XCTAssertTrue(forced.ocrInvoked)
        XCTAssertFalse(forced.skippedByFrameDiff)
        XCTAssertEqual(ocr.callCount, 2)
    }

    func testNonWhitelistedTargetSuppressesOCRClick() {
        let image = makeSolidImage()
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let ocr = MockTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Ad", confidence: 0.95, normalizedBoundingBox: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.1))
        ])
        let clicks = MockMouseClickDispatcher()
        let watcher = VisionScreenWatcher(
            screenCapture: MockScreenCaptureProvider(authorized: true),
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )

        let result = watcher.scanFrame(frame, target: nonWhitelistedTarget(), config: WatcherConfiguration())
        XCTAssertEqual(result.match?.kind, .skipAd)
        XCTAssertFalse(result.clicked)
        XCTAssertTrue(result.blockedNonWhitelisted)
        XCTAssertEqual(result.actionRecord?.kind, .blockedNonWhitelisted)
        XCTAssertTrue(clicks.clickedPoints.isEmpty)
    }

    // MARK: - 4. AXTargetMatcher with MockAXElementProvider

    func testAXTargetMatcherNestedTreeAndPress() {
        let nodes = [
            AXNodeSnapshot(id: "0", role: "AXWindow", title: "Player"),
            AXNodeSnapshot(id: "0.0", role: "AXGroup", title: "Controls"),
            AXNodeSnapshot(id: "0.0.0", role: "AXStaticText", title: "Skip Intro", actions: []),
            AXNodeSnapshot(id: "0.0.1", role: "AXButton", title: "Skip Intro", frame: CGRect(x: 900, y: 600, width: 120, height: 40), actions: ["AXPress"], isEnabled: false),
            AXNodeSnapshot(id: "0.0.2", role: "AXButton", title: "Skip Intro", frame: CGRect(x: 900, y: 600, width: 120, height: 40), actions: ["AXPress"], isEnabled: true),
        ]
        let mockAX = MockAXElementProvider(trusted: true, nodes: nodes)
        let matcher = AXTargetMatcher(provider: mockAX)

        let outcome = matcher.detectAndPress(target: whitelistedTarget(), configuration: WatcherConfiguration())
        XCTAssertEqual(outcome.status, .ready)
        XCTAssertEqual(outcome.match?.kind, .skipIntro)
        XCTAssertEqual(outcome.match?.signature, "skip_intro")
        XCTAssertEqual(outcome.match?.node.id, "0.0.2")
        XCTAssertTrue(outcome.pressed)
        XCTAssertFalse(outcome.blockedNonWhitelisted)
        XCTAssertEqual(outcome.actionRecord?.kind, .skipIntroClick)
        XCTAssertEqual(mockAX.pressedNodeIds, ["0.0.2"])
        XCTAssertEqual(mockAX.lastMaxDepth, AXTargetMatcher.defaultMaxDepth)
        XCTAssertEqual(mockAX.lastMaxNodes, AXTargetMatcher.defaultMaxNodes)
    }

    func testAXTargetMatcherCanonicalSignaturesAndNonWhitelistedSuppression() {
        let nodes = [
            AXNodeSnapshot(id: "b1", role: "AXButton", title: "Skip Ad", actions: ["AXPress"]),
            AXNodeSnapshot(id: "b2", role: "AXButton", label: "Skip Intro", actions: ["AXPress"]),
            AXNodeSnapshot(id: "b3", role: "AXButton", title: "Next Episode", actions: ["AXPress"]),
            AXNodeSnapshot(id: "b4", role: "AXButton", title: "Dismiss", actions: ["AXPress"]),
            AXNodeSnapshot(id: "b5", role: "AXButton", label: "Enter Full Screen", actions: ["AXPress"]),
        ]
        let mockAX = MockAXElementProvider(trusted: true, nodes: nodes)
        let matcher = AXTargetMatcher(provider: mockAX)

        let allMatches = matcher.matchNodes(nodes, allowedKinds: Set(AXTargetKind.allCases))
        XCTAssertEqual(
            allMatches.map(\.signature),
            ["skip_ad", "skip_intro", "next_episode", "dismiss_overlay", "fullscreen"]
        )

        // Non-whitelisted target must suppress press
        let blocked = matcher.detectAndPress(target: nonWhitelistedTarget(), configuration: WatcherConfiguration())
        XCTAssertEqual(blocked.match?.signature, "skip_ad")
        XCTAssertFalse(blocked.pressed)
        XCTAssertTrue(blocked.blockedNonWhitelisted)
        XCTAssertEqual(blocked.actionRecord?.kind, .blockedNonWhitelisted)
        XCTAssertTrue(mockAX.pressedNodeIds.isEmpty)

        // Untrusted AX reports accessibilityDenied without pressing
        let untrustedAX = MockAXElementProvider(trusted: false, nodes: nodes)
        let untrustedMatcher = AXTargetMatcher(provider: untrustedAX)
        let denied = untrustedMatcher.detectAndPress(target: whitelistedTarget(), configuration: WatcherConfiguration())
        XCTAssertEqual(denied.status, .accessibilityDenied)
        XCTAssertFalse(denied.pressed)
        XCTAssertTrue(untrustedAX.pressedNodeIds.isEmpty)
    }

    func testAXTargetMatcherExcludesWindowCloseChromeAndBareCloseButtons() {
        let nodes = [
            AXNodeSnapshot(id: "win-close", role: "AXButton", title: "Close", actions: ["AXPress"], subrole: "AXCloseButton"),
            AXNodeSnapshot(id: "win-dismiss-chrome", role: "AXButton", title: "Dismiss", actions: ["AXPress"], subrole: "AXCloseButton"),
            AXNodeSnapshot(id: "win-min", role: "AXButton", title: "Dismiss", actions: ["AXPress"], subrole: "AXMinimizeButton"),
            AXNodeSnapshot(id: "win-zoom", role: "AXButton", title: "Dismiss", actions: ["AXPress"], subrole: "AXZoomButton"),
            AXNodeSnapshot(id: "win-fs", role: "AXButton", title: "Dismiss", actions: ["AXPress"], subrole: "AXFullScreenButton"),
            AXNodeSnapshot(id: "tab-close", role: "AXButton", title: "Close", actions: ["AXPress"]),
        ]
        let mockAX = MockAXElementProvider(trusted: true, nodes: nodes)
        let matcher = AXTargetMatcher(provider: mockAX)

        let matches = matcher.matchNodes(nodes, allowedKinds: [.dismissOverlay])
        XCTAssertTrue(matches.isEmpty, "Window chrome subroles and bare 'Close' must not match overlay dismissal, got \(matches)")

        let outcome = matcher.detectAndPress(target: whitelistedTarget(), configuration: WatcherConfiguration())
        XCTAssertNil(outcome.match)
        XCTAssertFalse(outcome.pressed)
        XCTAssertTrue(mockAX.pressedNodeIds.isEmpty)

        // Explicit modal dismiss buttons still match
        let modalNodes = [
            AXNodeSnapshot(id: "modal-close", role: "AXButton", title: "Close Modal", actions: ["AXPress"]),
        ]
        let modalMatches = matcher.matchNodes(modalNodes, allowedKinds: [.dismissOverlay])
        XCTAssertEqual(modalMatches.count, 1)
        XCTAssertEqual(modalMatches.first?.kind, .dismissOverlay)
    }

    // MARK: - 5. Cancellation & Kill-Switch Dispatch Gate

    func testVisionScreenWatcherAbortsAfterCaptureWhenTaskCancelledOrClickGateBlocked() async throws {
        let image = makeSolidImage(width: 1280, height: 720)
        let frame = CapturedScreenFrame(image: image, screenBounds: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let captureStarted = XCTestExpectation(description: "Capture suspended")
        let gatedCapture = GatedScreenCaptureProvider(frame: frame) {
            captureStarted.fulfill()
        }
        let ocr = MockTextRecognizer(observations: [
            OCRTextObservation(text: "Skip Ad", confidence: 0.95, normalizedBoundingBox: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.1))
        ])
        let clicks = MockMouseClickDispatcher()
        let watcher = VisionScreenWatcher(
            screenCapture: gatedCapture,
            frameDiffDetector: FrameDiffDetector(),
            textRecognizer: ocr,
            mouseDispatcher: clicks
        )

        let target = whitelistedTarget()
        let config = WatcherConfiguration()

        // 1. Cancellation during suspended capture must skip OCR and mouse click
        let task = Task {
            await watcher.detectAndEvaluate(target: target, config: config, forceScan: true)
        }
        await fulfillment(of: [captureStarted], timeout: 2.0)
        task.cancel()
        await gatedCapture.resume()
        let cancelledResult = await task.value

        XCTAssertFalse(cancelledResult.clicked)
        XCTAssertFalse(cancelledResult.ocrInvoked)
        XCTAssertEqual(ocr.callCount, 0)
        XCTAssertTrue(clicks.clickedPoints.isEmpty)

        // 2. canDispatchClick returning false prevents mouse click even when OCR finds a match
        let gatedResult = await watcher.detectAndEvaluate(
            target: target,
            config: config,
            forceScan: true,
            canDispatchClick: { false }
        )
        XCTAssertEqual(gatedResult.match?.kind, .skipAd)
        XCTAssertFalse(gatedResult.clicked)
        XCTAssertNil(gatedResult.actionRecord)
        XCTAssertTrue(clicks.clickedPoints.isEmpty)

        // 3. detectMatch returns match + frame without clicking
        let detection = await watcher.detectMatch(target: target, config: config, forceScan: true)
        XCTAssertEqual(detection.status, .ready)
        XCTAssertEqual(detection.match?.kind, .skipAd)
        XCTAssertNotNil(detection.frame)
        XCTAssertTrue(clicks.clickedPoints.isEmpty)
    }
}

// MARK: - Test Doubles

private final class MockMouseClickDispatcher: MouseClickDispatching, @unchecked Sendable {
    private let lock = NSLock()
    private var _clickedPoints: [CGPoint] = []

    var clickedPoints: [CGPoint] {
        lock.lock()
        defer { lock.unlock() }
        return _clickedPoints
    }

    func click(atScreenPoint point: CGPoint) {
        lock.lock()
        _clickedPoints.append(point)
        lock.unlock()
    }
}

private final class MockTextRecognizer: TextRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private let observations: [OCRTextObservation]
    private var _callCount = 0

    init(observations: [OCRTextObservation]) {
        self.observations = observations
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func recognizeText(in image: CGImage, usesLanguageCorrection: Bool, fastMode: Bool) throws -> [OCRTextObservation] {
        lock.lock()
        _callCount += 1
        lock.unlock()
        return observations
    }
}

private final class MockScreenCaptureProvider: ScreenCapturing, @unchecked Sendable {
    private let authorized: Bool
    private let frame: CapturedScreenFrame?

    init(authorized: Bool, frame: CapturedScreenFrame? = nil) {
        self.authorized = authorized
        self.frame = frame
    }

    func isAuthorized() -> Bool {
        authorized
    }

    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        guard authorized else { throw ScreenCaptureError.permissionDenied }
        guard let frame else { throw ScreenCaptureError.windowNotFound(bundleId: bundleId) }
        return frame
    }
}

private final class MockAXElementProvider: AXElementProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let trusted: Bool
    private let nodes: [AXNodeSnapshot]
    private var _pressedNodeIds: [String] = []
    private var _lastMaxDepth: Int?
    private var _lastMaxNodes: Int?

    init(trusted: Bool, nodes: [AXNodeSnapshot]) {
        self.trusted = trusted
        self.nodes = nodes
    }

    var pressedNodeIds: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _pressedNodeIds
    }

    var lastMaxDepth: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _lastMaxDepth
    }

    var lastMaxNodes: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _lastMaxNodes
    }

    func isTrusted() -> Bool {
        trusted
    }

    func focusedWindowTree(pid: pid_t, maxDepth: Int, maxNodes: Int) -> [AXNodeSnapshot] {
        lock.lock()
        _lastMaxDepth = maxDepth
        _lastMaxNodes = maxNodes
        lock.unlock()
        return Array(nodes.prefix(maxNodes))
    }

    func performPress(nodeId: String, pid: pid_t) -> Bool {
        lock.lock()
        _pressedNodeIds.append(nodeId)
        lock.unlock()
        return true
    }
}

private actor GatedScreenCaptureProvider: ScreenCapturing {
    private let frame: CapturedScreenFrame
    private let onStart: @Sendable () -> Void
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    init(frame: CapturedScreenFrame, onStart: @escaping @Sendable () -> Void) {
        self.frame = frame
        self.onStart = onStart
    }

    nonisolated func isAuthorized() -> Bool { true }

    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        onStart()
        if !opened {
            await withCheckedContinuation { cont in
                if opened {
                    cont.resume()
                } else {
                    continuation = cont
                }
            }
        }
        return frame
    }

    func resume() {
        opened = true
        let cont = continuation
        continuation = nil
        cont?.resume()
    }
}
