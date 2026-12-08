import Foundation
import MacroDeckCore
import WebKit
import XCTest

final class ChromiumWatcherTests: XCTestCase {

    // MARK: - WKWebView DOM Fixture Tests

    @MainActor
    func testMutationObserverDynamicAdFastForwardSkipClickAndRestore() async throws {
        let webView = try await loadMockPlayerWebView()
        let config = WatcherConfiguration()

        _ = try await eval(webView, "window.mockPlayer.setNormalContent({ duration: 600, currentTime: 12, playbackRate: 1.5, muted: false })")

        let initialScan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertTrue(initialScan.foundVideo)
        XCTAssertTrue(initialScan.observerInstalled)
        XCTAssertFalse(initialScan.adShowing)
        XCTAssertEqual(initialScan.playbackRate, 1.5)
        XCTAssertEqual(initialScan.muted, false)

        // Dynamically insert ad DOM without polling again first; MutationObserver should react immediately.
        _ = try await eval(webView, "window.mockPlayer.insertAd({ duration: 120, currentTime: 0, withSkipButton: true })")
        try await Task.sleep(nanoseconds: 40_000_000)

        let rateDuringAd = try await eval(webView, "document.getElementById('main-video').playbackRate") as? Double
        let mutedDuringAd = try await eval(webView, "document.getElementById('main-video').muted") as? Bool
        let skipClicks = try await eval(webView, "window.mockPlayerState.skipAdClicks") as? Int
        XCTAssertEqual(rateDuringAd, 16.0)
        XCTAssertEqual(mutedDuringAd, true)
        XCTAssertEqual(skipClicks, 1)

        // Subsequent poll still surfaces the observer-captured skip click and active ad action.
        let adScan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertTrue(adScan.adShowing)
        XCTAssertEqual(adScan.adAction, "fast_forward_16x")
        XCTAssertFalse(adScan.playbackRateClamped)
        XCTAssertEqual(adScan.playbackRate, 16.0)
        XCTAssertEqual(adScan.muted, true)
        XCTAssertTrue(adScan.clickedSkip)
        XCTAssertEqual(adScan.clickSignature, "skip_ad")

        // End ad and verify original playbackRate & muted state are restored.
        _ = try await eval(webView, "window.mockPlayer.endAd()")
        try await Task.sleep(nanoseconds: 40_000_000)

        let postAdScan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertFalse(postAdScan.adShowing)
        XCTAssertEqual(postAdScan.playbackRate, 1.5)
        XCTAssertEqual(postAdScan.muted, false)
    }

    @MainActor
    func testClampedPlaybackRateFallsBackToSeekEndAndMutes() async throws {
        let webView = try await loadMockPlayerWebView()
        let config = WatcherConfiguration()

        _ = try await eval(webView, "window.mockPlayer.insertAd({ duration: 120, currentTime: 0, maxPlaybackRate: 2.0, withSkipButton: false })")

        let scan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))
        XCTAssertTrue(scan.foundVideo)
        XCTAssertTrue(scan.adShowing)
        XCTAssertTrue(scan.playbackRateClamped)
        XCTAssertEqual(scan.playbackRate, 2.0)
        XCTAssertEqual(scan.muted, true)
        XCTAssertEqual(scan.adAction, "seek_end_fallback")
        XCTAssertEqual(scan.currentTime ?? -1, 119.5, accuracy: 0.05)
    }

    @MainActor
    func testOverlayRemovalClearsScrollLockWithoutRemovingVideoAncestor() async throws {
        let webView = try await loadMockPlayerWebView()
        let config = WatcherConfiguration()

        _ = try await eval(webView, "window.mockPlayer.showModalOverlayWithScrollLock()")
        let scan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: config))

        XCTAssertEqual(scan.dismissedOverlayCount, 1)

        let modalDisplay = try await eval(webView, "getComputedStyle(document.getElementById('modal-overlay')).display") as? String
        let bodyOverflow = try await eval(webView, "getComputedStyle(document.body).overflow") as? String
        let htmlOverflow = try await eval(webView, "getComputedStyle(document.documentElement).overflow") as? String
        let ancestorDisplay = try await eval(webView, "getComputedStyle(document.getElementById('player-dialog-wrapper')).display") as? String
        let videoStillInAncestor = try await eval(webView, "document.getElementById('player-dialog-wrapper').contains(document.getElementById('main-video'))") as? Bool

        XCTAssertEqual(modalDisplay, "none")
        XCTAssertNotEqual(bodyOverflow, "hidden")
        XCTAssertNotEqual(htmlOverflow, "hidden")
        XCTAssertNotEqual(ancestorDisplay, "none")
        XCTAssertEqual(videoStillInAncestor, true)
    }

    @MainActor
    func testSkipIntroSeek85Seconds() async throws {
        let webView = try await loadMockPlayerWebView()
        _ = try await eval(webView, "window.mockPlayer.setNormalContent({ duration: 600, currentTime: 10 })")

        let result = try await decodeScan(webView, ChromiumDOMScripts.skipIntroScript(seconds: 85))
        XCTAssertTrue(result.foundVideo)
        XCTAssertEqual(result.currentTime ?? -1, 95.0, accuracy: 0.05)
    }

    @MainActor
    func testNextEpisodeButtonClick() async throws {
        let webView = try await loadMockPlayerWebView()
        _ = try await eval(webView, "window.mockPlayer.showNextEpisodeButton()")

        let result = try await decodeScan(webView, ChromiumDOMScripts.clickNextEpisodeScript())
        XCTAssertTrue(result.foundVideo)
        XCTAssertTrue(result.clickedNextEpisode)
        XCTAssertEqual(result.clickSignature, "next_episode")

        let clicks = try await eval(webView, "window.mockPlayerState.nextEpisodeClicks") as? Int
        XCTAssertEqual(clicks, 1)
    }

    @MainActor
    func testPlaybackSpeedStepsResetMuteAndFullscreenScripts() async throws {
        let webView = try await loadMockPlayerWebView()

        for speed in [2.0, 4.0, 8.0, 16.0] {
            let speedResult = try await decodeScan(webView, ChromiumDOMScripts.setPlaybackRateScript(rate: speed))
            XCTAssertTrue(speedResult.foundVideo)
            XCTAssertFalse(speedResult.playbackRateClamped)
            XCTAssertEqual(speedResult.playbackRate, speed)
        }

        let resetResult = try await decodeScan(webView, ChromiumDOMScripts.setPlaybackRateScript(rate: 1.0))
        XCTAssertEqual(resetResult.playbackRate, 1.0)

        let muteOn = try await decodeScan(webView, ChromiumDOMScripts.toggleMuteScript())
        XCTAssertEqual(muteOn.muted, true)
        let muteOff = try await decodeScan(webView, ChromiumDOMScripts.toggleMuteScript())
        XCTAssertEqual(muteOff.muted, false)

        let fsResult = try await decodeScan(webView, ChromiumDOMScripts.toggleFullscreenScript())
        XCTAssertEqual(fsResult.fullscreen, true)
        let fsCalls = try await eval(webView, "window.mockPlayerState.fullscreenToggleCalls") as? Int
        XCTAssertEqual(fsCalls, 1)
    }

    @MainActor
    func testAutoSkipConfigFlagsRespected() async throws {
        let webView = try await loadMockPlayerWebView()
        let disabledConfig = WatcherConfiguration(autoSkipAds: false, autoDismissOverlays: false, autoSkipIntro: false)

        _ = try await eval(webView, "window.mockPlayer.insertAd({ duration: 120, withSkipButton: true })")
        _ = try await eval(webView, "window.mockPlayer.showSkipIntroButton()")
        _ = try await eval(webView, "window.mockPlayer.showModalOverlayWithScrollLock()")

        let scan = try await decodeScan(webView, ChromiumDOMScripts.ensureObserverAndScanScript(config: disabledConfig))
        XCTAssertFalse(scan.clickedSkip)
        XCTAssertNil(scan.adAction)
        XCTAssertEqual(scan.dismissedOverlayCount, 0)

        let adClicks = try await eval(webView, "window.mockPlayerState.skipAdClicks") as? Int
        let introClicks = try await eval(webView, "window.mockPlayerState.skipIntroClicks") as? Int
        XCTAssertEqual(adClicks, 0)
        XCTAssertEqual(introClicks, 0)
    }

    // MARK: - ChromiumBridge Tests (Configurable Bundle IDs, Arc Hierarchy, Errors)

    func testChromiumBridgeSupportsConfigurableBundleIds() async throws {
        for bundleId in ["com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi"] {
            let mockExec = MockAppleScriptExecutor { script, _ in
                XCTAssertTrue(script.contains("tell application id \"\(bundleId)\""), "Expected bundleId \(bundleId) in AppleScript")
                return #"{"foundVideo":true,"adShowing":false,"playbackRateClamped":false,"playbackRate":2.0,"clickedSkip":false,"clickedNextEpisode":false,"dismissedOverlayCount":0,"observerInstalled":true}"#
            }
            let config = WatcherConfiguration(chromiumBundleIds: [bundleId])
            let bridge = ChromiumBridge(appleScriptExecutor: mockExec)
            let result = try await bridge.evaluateDOMWatcherTick(
                bundleId: bundleId,
                preferredWindowTitle: nil,
                config: config
            )
            XCTAssertTrue(result.foundVideo)
            XCTAssertEqual(result.playbackRate, 2.0)
        }
    }

    func testArcWindowHierarchySkipsLittleArcAndMatchesPreferredTitle() async throws {
        let probeOutput = [
            "1<<<MD_COL>>>Little Arc<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>false",
            "2<<<MD_COL>>>YouTube Minimized<<<MD_COL>>>true<<<MD_COL>>>true<<<MD_COL>>>true",
            "3<<<MD_COL>>>YouTube - Watch<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>true",
            "4<<<MD_COL>>>Netflix - Episode 1<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>true",
        ].joined(separator: "<<<MD_ROW>>>") + "<<<MD_ROW>>>"

        let defaultExec = MockAppleScriptExecutor { script, _ in
            if script.contains("repeat with i from 1 to winCount") {
                return probeOutput
            }
            XCTAssertTrue(script.contains("tell application id \"company.thebrowser.Browser\""))
            XCTAssertTrue(script.contains("active tab of window 3"), "Should skip Little Arc (1) and minimized (2) and pick window 3")
            XCTAssertTrue(script.contains(#"if tabURL is "" or tabURL is "about:blank" or tabURL is "missing value" then return "__MACRODECK_NO_TAB__""#))
            return #"{"foundVideo":true,"adShowing":false,"playbackRateClamped":false,"playbackRate":1.0,"clickedSkip":false,"clickedNextEpisode":false,"dismissedOverlayCount":0,"observerInstalled":true}"#
        }
        let bridge = ChromiumBridge(appleScriptExecutor: defaultExec)
        let defaultResult = try await bridge.evaluateDOMWatcherTick(
            bundleId: ChromiumBridge.arcBundleId,
            preferredWindowTitle: nil,
            config: WatcherConfiguration()
        )
        XCTAssertTrue(defaultResult.foundVideo)
        XCTAssertEqual(defaultExec.recordedScripts.count, 2)

        let preferredExec = MockAppleScriptExecutor { script, _ in
            if script.contains("repeat with i from 1 to winCount") {
                return probeOutput
            }
            XCTAssertTrue(script.contains("active tab of window 4"), "Should match preferredWindowTitle Netflix on window 4")
            return #"{"foundVideo":true,"adShowing":false,"playbackRateClamped":false,"playbackRate":1.0,"clickedSkip":false,"clickedNextEpisode":false,"dismissedOverlayCount":0,"observerInstalled":true}"#
        }
        let preferredBridge = ChromiumBridge(appleScriptExecutor: preferredExec)
        let preferredResult = try await preferredBridge.executePlaybackScript(
            bundleId: ChromiumBridge.arcBundleId,
            preferredWindowTitle: "Netflix",
            script: ChromiumDOMScripts.toggleMuteScript()
        )
        XCTAssertTrue(preferredResult.foundVideo)
    }

    func testFrontWindowFailureFallsBackToWindowHierarchy() async throws {
        let probeOutput = [
            "1<<<MD_COL>>>DevTools - localhost<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>false",
            "2<<<MD_COL>>>Twitch - Live Stream<<<MD_COL>>>true<<<MD_COL>>>false<<<MD_COL>>>true",
        ].joined(separator: "<<<MD_ROW>>>") + "<<<MD_ROW>>>"

        let fallbackExec = MockAppleScriptExecutor { script, _ in
            if script.contains("active tab of front window") {
                return "__MACRODECK_NO_TAB__"
            }
            if script.contains("repeat with i from 1 to winCount") {
                return probeOutput
            }
            XCTAssertTrue(script.contains("active tab of window 2"))
            return #"{"foundVideo":true,"adShowing":false,"playbackRateClamped":false,"playbackRate":1.0,"clickedSkip":false,"clickedNextEpisode":false,"dismissedOverlayCount":0,"observerInstalled":true}"#
        }

        let bridge = ChromiumBridge(appleScriptExecutor: fallbackExec)
        let result = try await bridge.evaluateDOMWatcherTick(
            bundleId: "com.google.Chrome",
            preferredWindowTitle: nil,
            config: WatcherConfiguration()
        )
        XCTAssertTrue(result.foundVideo)
        XCTAssertEqual(fallbackExec.recordedScripts.count, 3)
    }

    func testChromiumBridgeDeterministicErrorClassification() async {
        let cases: [(String, ChromiumBridgeStatus)] = [
            ("execution error: Not authorized to send Apple events to Google Chrome. (-1743)", .automationDenied),
            ("Not authorized to send Apple events", .automationDenied),
            ("execution error: Google Chrome got an error: Executing JavaScript through AppleScript is turned off. To turn it on, from the menu bar, go to View > Developer > Allow JavaScript from Apple Events.", .jsFromAppleEventsDisabled),
            ("AppleScript error (-1728)", .jsFromAppleEventsDisabled),
            ("Can't get active tab of window 1", .noActiveTab),
            ("Missing window", .noActiveTab),
            ("SyntaxError: Unexpected token", .scriptError),
        ]

        for (message, expectedStatus) in cases {
            let classified = ChromiumBridgeError.classify(message: message)
            XCTAssertEqual(classified.status, expectedStatus, "Failed for message: \(message)")

            let mockExec = MockAppleScriptExecutor { _, _ in
                throw NSError(domain: "AppleScriptTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            let bridge = ChromiumBridge(appleScriptExecutor: mockExec)
            do {
                _ = try await bridge.executePlaybackScript(
                    bundleId: ChromiumBridge.arcBundleId,
                    preferredWindowTitle: nil,
                    script: ChromiumDOMScripts.toggleMuteScript()
                )
                XCTFail("Expected ChromiumBridgeError for message: \(message)")
            } catch let error as ChromiumBridgeError {
                XCTAssertEqual(error.status, expectedStatus)
            } catch {
                XCTFail("Unexpected error type: \(error)")
            }
        }
    }

    // MARK: - Helpers

    @MainActor
    private func loadMockPlayerWebView() async throws -> WKWebView {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mock-player.html")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path), "Missing fixture at \(fixtureURL.path)")

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720), configuration: configuration)
        let delegate = WebViewNavigationAwaiter()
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
        guard let jsonString = raw as? String, let data = jsonString.data(using: .utf8) else {
            throw NSError(domain: "ChromiumWatcherTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Expected JSON string from WKWebView, got: \(String(describing: raw))"
            ])
        }
        return try JSONDecoder().decode(ChromiumDOMScanResult.self, from: data)
    }
}

@MainActor
private final class WebViewNavigationAwaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

private final class MockAppleScriptExecutor: AppleScriptExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var _recordedScripts: [String] = []
    private let handler: @Sendable (String, TimeInterval) throws -> String

    var recordedScripts: [String] { lock.withLock { _recordedScripts } }

    init(handler: @escaping @Sendable (String, TimeInterval) throws -> String) {
        self.handler = handler
    }

    func runAppleScript(_ script: String, timeout: TimeInterval) async throws -> String {
        lock.withLock { _recordedScripts.append(script) }
        return try handler(script, timeout)
    }
}
