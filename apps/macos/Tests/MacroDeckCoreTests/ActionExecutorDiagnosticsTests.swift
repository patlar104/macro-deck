import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IssueReporting
import IssueReportingTestSupport
import os
import XCTest
@testable import MacroDeckCore

final class ActionExecutorDiagnosticsTests: XCTestCase {

    // MARK: - 1. Carbon kVK_* KeyCodeMapper Coverage

    func testKeyCodeMapperSupportsExtendedNavigationAndFunctionKeys() {
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "a"), CGKeyCode(kVK_ANSI_A))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "return"), CGKeyCode(kVK_Return))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "enter"), CGKeyCode(kVK_Return))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "home"), CGKeyCode(kVK_Home))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "end"), CGKeyCode(kVK_End))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "pageup"), CGKeyCode(kVK_PageUp))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "pagedown"), CGKeyCode(kVK_PageDown))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "forwarddelete"), CGKeyCode(kVK_ForwardDelete))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "f13"), CGKeyCode(kVK_F13))
        XCTAssertEqual(KeyCodeMapper.keyCode(for: "f20"), CGKeyCode(kVK_F20))
        XCTAssertNil(KeyCodeMapper.keyCode(for: "nonexistent-key"))
    }

    // MARK: - 2. Unified KeyEventSink & Unmapped Key Diagnostics

    func testActionRouterUsesSingleSinkForMediaKeysAndEmitsUnmappedKeyDiagnostic() {
        let sink = RecordingKeySink()
        let diagnostics = DiagnosticCollector()
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: sink),
            audioController: StubAudioController(),
            onDiagnostic: { diagnostics.append($0) }
        )

        let profile = DeckProfile(
            id: "diag-test",
            name: "Diag Test",
            grid: DeckGridSpec(columns: 2, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-media",
                    col: 0,
                    bindings: ["press": DeckAction(type: .mediaKey, mediaKey: .playPause)]
                ),
                makeWidget(
                    id: "btn-bad-key",
                    col: 1,
                    bindings: ["press": DeckAction(type: .hotkey, key: "not_a_real_key", modifiers: [.cmd])]
                )
            ]
        )

        _ = router.handle(event: ControlEventMessage(widgetId: "btn-media", event: .press), in: profile, clientId: "c1")
        XCTAssertEqual(sink.mediaKeys, [MediaKeyExecutor.nxKeyTypePlay])

        _ = router.handle(event: ControlEventMessage(widgetId: "btn-bad-key", event: .press), in: profile, clientId: "c1")
        XCTAssertEqual(diagnostics.items.count, 1)
        XCTAssertEqual(diagnostics.items.first?.code, .unmappedKey)
        XCTAssertEqual(diagnostics.items.first?.severity, .warning)
        XCTAssertEqual(diagnostics.items.first?.widgetId, "btn-bad-key")
    }

    // MARK: - 3. Shell Command Guard & Async Non-Zero Exit Capture

    func testShellCommandBlockedEmitsDiagnosticAndSkipsExecution() {
        let diagnostics = DiagnosticCollector()
        let ran = OSAllocatedUnfairLock(initialState: false)
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: RecordingKeySink()),
            audioController: StubAudioController(),
            allowShellCommands: false,
            onDiagnostic: { diagnostics.append($0) },
            shellRunner: { _, _, _ in
                ran.withLock { $0 = true }
            }
        )

        let profile = DeckProfile(
            id: "shell-test",
            name: "Shell Test",
            grid: DeckGridSpec(columns: 1, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-shell",
                    bindings: ["press": DeckAction(type: .shellCommand, command: "echo hi")]
                )
            ]
        )

        _ = router.handle(event: ControlEventMessage(widgetId: "btn-shell", event: .press), in: profile, clientId: "c1")
        XCTAssertFalse(ran.withLock { $0 })
        XCTAssertEqual(diagnostics.items.count, 1)
        XCTAssertEqual(diagnostics.items.first?.code, .shellCommandsDisabled)
        XCTAssertEqual(diagnostics.items.first?.widgetId, "btn-shell")
    }

    func testEnabledShellCommandCapturesNonZeroExitAsynchronously() {
        let expectation = expectation(description: "Shell command failure diagnostic emitted")
        let diagnostics = DiagnosticCollector()

        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: RecordingKeySink()),
            audioController: StubAudioController(),
            allowShellCommands: true,
            onDiagnostic: { diag in
                diagnostics.append(diag)
                if diag.code == .shellCommandFailed {
                    expectation.fulfill()
                }
            }
        )

        let profile = DeckProfile(
            id: "shell-fail",
            name: "Shell Fail",
            grid: DeckGridSpec(columns: 1, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-fail",
                    bindings: ["press": DeckAction(type: .shellCommand, command: "echo 'boom' >&2; exit 42")]
                )
            ]
        )

        _ = router.handle(event: ControlEventMessage(widgetId: "btn-fail", event: .press), in: profile, clientId: "c1")
        wait(for: [expectation], timeout: 5.0)

        let diag = diagnostics.items.first
        XCTAssertEqual(diag?.code, .shellCommandFailed)
        XCTAssertEqual(diag?.severity, .error)
        XCTAssertEqual(diag?.widgetId, "btn-fail")
        XCTAssertTrue(diag?.message.contains("42") ?? false)
    }

    // MARK: - 4. Missing App Bundle Diagnostic & Scoped Audio State Updates

    func testMissingAppBundleEmitsAppNotFoundDiagnostic() {
        let diagnostics = DiagnosticCollector()
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: RecordingKeySink()),
            audioController: StubAudioController(),
            onDiagnostic: { diagnostics.append($0) }
        )

        let profile = DeckProfile(
            id: "app-test",
            name: "App Test",
            grid: DeckGridSpec(columns: 1, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-missing-app",
                    bindings: ["press": DeckAction(type: .launchApp, bundleId: "com.macrodeck.definitely-does-not-exist.app")]
                )
            ]
        )

        _ = router.handle(event: ControlEventMessage(widgetId: "btn-missing-app", event: .press), in: profile, clientId: "c1")
        XCTAssertEqual(diagnostics.items.count, 1)
        XCTAssertEqual(diagnostics.items.first?.code, .appNotFound)
        XCTAssertEqual(diagnostics.items.first?.widgetId, "btn-missing-app")
    }

    func testSystemVolumeUpdateOnlyReturnsAudioWidgetStates() {
        let watcher = StubWatcherStateProvider()
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: RecordingKeySink()),
            audioController: StubAudioController(),
            watcherStateProvider: watcher
        )

        let profile = DeckProfile(
            id: "mixed-states",
            name: "Mixed States",
            grid: DeckGridSpec(columns: 2, rows: 1),
            widgets: [
                makeWidget(
                    id: "slider-vol",
                    type: .slider,
                    col: 0,
                    config: WidgetConfig(stateSource: "system.volume"),
                    bindings: ["valueChange": DeckAction(type: .systemVolume, volumeMode: .set)]
                ),
                makeWidget(
                    id: "btn-watcher",
                    col: 1,
                    config: WidgetConfig(stateSource: "watcher.mode")
                )
            ]
        )

        let result = router.handle(
            event: ControlEventMessage(widgetId: "slider-vol", event: .sliderChange, value: 0.75),
            in: profile,
            clientId: "c1"
        )
        XCTAssertEqual(result.stateUpdates["slider-vol"]?.value, 0.75)
        XCTAssertNil(result.stateUpdates["btn-watcher"])

        let initial = router.currentInitialState(for: profile)
        XCTAssertNotNil(initial["slider-vol"])
        XCTAssertNotNil(initial["btn-watcher"])
    }

    // MARK: - 5. SystemKeyEventSink Accessibility Warning & Poster Failure

    func testSystemKeyEventSinkDeduplicatesRearmsAndReportsPosterFailure() {
        let trusted = OSAllocatedUnfairLock(initialState: false)
        let diagnostics = DiagnosticCollector()
        let sink = SystemKeyEventSink(
            accessibilityChecker: { trusted.withLock { $0 } },
            onDiagnostic: { diagnostics.append($0) },
            keyPoster: { _, _, _ in true },
            mediaKeyPoster: { _ in false }
        )

        // First two untrusted calls emit only one accessibility warning
        sink.postKey(keyCode: CGKeyCode(kVK_ANSI_A), isKeyDown: true, flags: [])
        sink.postKey(keyCode: CGKeyCode(kVK_ANSI_A), isKeyDown: false, flags: [])
        XCTAssertEqual(diagnostics.items.filter { $0.code == .accessibilityNotTrusted }.count, 1)

        // Grant trust -> resets warning latch
        trusted.withLock { $0 = true }
        sink.postKey(keyCode: CGKeyCode(kVK_ANSI_A), isKeyDown: true, flags: [])

        // Revoke trust -> warns once again
        trusted.withLock { $0 = false }
        sink.postKey(keyCode: CGKeyCode(kVK_ANSI_A), isKeyDown: false, flags: [])
        XCTAssertEqual(diagnostics.items.filter { $0.code == .accessibilityNotTrusted }.count, 2)

        // Failed media poster emits keyEventCreationFailed
        sink.postSystemMediaKey(nxKeyType: MediaKeyExecutor.nxKeyTypePlay)
        XCTAssertEqual(diagnostics.items.filter { $0.code == .keyEventCreationFailed }.count, 1)
    }

    // MARK: - 6. Coordinator Missing Profile Switch Diagnostic

    @MainActor
    func testCoordinatorRecordsAndDismissesMissingProfileDiagnostic() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-diag-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coordinator = try MacroDeckCoordinator(storageDirectory: tempDir, startBackgroundWatchers: false)
        let profile = DeckProfile(
            id: "missing-target-host",
            name: "Missing Target Host",
            grid: DeckGridSpec(columns: 1, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-bad-switch",
                    bindings: ["press": DeckAction(type: .switchProfile, profileId: "does-not-exist")]
                )
            ]
        )
        try coordinator.saveProfileFromEditor(profile)
        coordinator.selectProfile(id: profile.id, pin: true)

        await coordinator.server(
            coordinator.server,
            didReceiveControlEvent: ControlEventMessage(widgetId: "btn-bad-switch", event: .press),
            from: "client-1"
        )

        XCTAssertEqual(coordinator.lastActionDiagnostic?.code, .profileNotFound)
        XCTAssertEqual(coordinator.lastActionDiagnostic?.widgetId, "btn-bad-switch")

        coordinator.dismissActionDiagnostics()
        XCTAssertNil(coordinator.lastActionDiagnostic)
        XCTAssertTrue(coordinator.recentActionDiagnostics.isEmpty)
    }

    // MARK: - 7. Sauce Layout-Aware Resolver & Background-Thread Safety

    @MainActor
    func testSauceKeyCodeResolverCachesOnMainActorAndReadsSafelyOffMainThread() async {
        let resolver = SauceKeyCodeResolver()
        resolver.startObserving()
        defer { resolver.stopObserving() }

        let resolvedOffMain = await Task.detached {
            (
                v: resolver.keyCode(for: "v", modifiers: [.cmd]),
                enter: resolver.keyCode(for: "return", modifiers: []),
                unknown: resolver.keyCode(for: "not-a-key", modifiers: [])
            )
        }.value

        XCTAssertNotNil(resolvedOffMain.v)
        XCTAssertEqual(resolvedOffMain.enter, CGKeyCode(kVK_Return))
        XCTAssertNil(resolvedOffMain.unknown)
    }

    func testHotkeyExecutorRespectsCustomLayoutKeyCodeResolverAndCommandFlag() {
        let sink = RecordingKeySink()
        // Simulate a Dvorak-QWERTY ⌘ layout where plain 'v' is keyCode 47, but ⌘V uses QWERTY keyCode 9.
        let customResolver = StubLayoutResolver(normal: ["v": 47], withCommand: ["v": 9])
        let executor = HotkeyExecutor(sink: sink, keyCodeResolver: customResolver)

        executor.tapHotkey(key: "v", modifiers: [], clientId: "c1")
        executor.tapHotkey(key: "v", modifiers: [.cmd], clientId: "c1")

        XCTAssertEqual(sink.keyCodes, [47, 47, 9, 9])
    }

    // MARK: - 8. IssueReporting Invariant Guards

    func testIssueReportingFlagsBrokenHostInvariants() {
        let sink = RecordingKeySink()
        let executor = HotkeyExecutor(sink: sink)

        expectReportsIssue("Empty clientId should report an issue") {
            executor.holdModifiers([.cmd], clientId: "")
        } matching: { issue in
            issue.description.contains("empty clientId")
        }
        XCTAssertTrue(sink.keyCodes.isEmpty)

        let router = ActionRouter(
            hotkeyExecutor: executor,
            audioController: StubAudioController(),
            watcherHandler: nil
        )
        let profile = DeckProfile(
            id: "broken-host-profile",
            name: "Broken Host Profile",
            grid: DeckGridSpec(columns: 2, rows: 1),
            widgets: [
                makeWidget(
                    id: "btn-unwired-watcher",
                    col: 0,
                    bindings: ["press": DeckAction(type: .watcherControl, watcherCommand: .togglePause)]
                ),
                makeWidget(
                    id: "btn-empty-hotkey",
                    col: 1,
                    bindings: ["press": DeckAction(type: .hotkey, key: nil)]
                )
            ]
        )

        expectReportsIssue("Unwired watcherHandler should report an issue") {
            _ = router.handle(
                event: ControlEventMessage(widgetId: "btn-unwired-watcher", event: .press),
                in: profile,
                clientId: "c1"
            )
        } matching: { issue in
            issue.description.contains("no watcherHandler is wired")
        }

        expectReportsIssue("Hotkey action missing required key should report an issue") {
            _ = router.handle(
                event: ControlEventMessage(widgetId: "btn-empty-hotkey", event: .press),
                in: profile,
                clientId: "c1"
            )
        } matching: { issue in
            issue.description.contains("missing required 'key'")
        }
    }

    // MARK: - 9. HostSettings Persistence & Environment Isolation

    @MainActor
    func testAllowShellCommandsPersistsAcrossCoordinatorRestartsAndStaysIsolated() throws {
        let dirA = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-settings-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-settings-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        // Fresh storage defaults safely to false and does not create host-settings.json on init
        let first = try MacroDeckCoordinator(storageDirectory: dirA, startBackgroundWatchers: false)
        XCTAssertFalse(first.allowShellCommands)
        XCTAssertFalse(first.actionRouter.allowShellCommands)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.hostSettingsStore.fileURL.path))

        // Enabling persists to host-settings.json
        first.allowShellCommands = true
        XCTAssertTrue(first.actionRouter.allowShellCommands)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.hostSettingsStore.fileURL.path))

        // Separate storage directory (e.g. prod vs debug) remains isolated at false
        let isolated = try MacroDeckCoordinator(storageDirectory: dirB, startBackgroundWatchers: false)
        XCTAssertFalse(isolated.allowShellCommands)
        XCTAssertFalse(isolated.actionRouter.allowShellCommands)

        // New coordinator on same storage restores true
        let restarted = try MacroDeckCoordinator(storageDirectory: dirA, startBackgroundWatchers: false)
        XCTAssertTrue(restarted.allowShellCommands)
        XCTAssertTrue(restarted.actionRouter.allowShellCommands)

        // Disabling persists false back
        restarted.allowShellCommands = false
        let restartedAgain = try MacroDeckCoordinator(storageDirectory: dirA, startBackgroundWatchers: false)
        XCTAssertFalse(restartedAgain.allowShellCommands)
        XCTAssertFalse(restartedAgain.actionRouter.allowShellCommands)
    }

    // MARK: - Helpers

    private func makeWidget(
        id: String,
        type: WidgetType = .button,
        col: Int = 0,
        row: Int = 0,
        config: WidgetConfig? = nil,
        bindings: [String: DeckAction]? = nil
    ) -> DeckWidget {
        DeckWidget(
            id: id,
            type: type,
            col: col,
            row: row,
            style: WidgetStyle(label: id),
            haptic: HapticSpec(profile: .mechanicalClick),
            config: config,
            bindings: bindings
        )
    }
}

// MARK: - Test Doubles

private final class DiagnosticCollector: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [ActionDiagnostic]())
    var items: [ActionDiagnostic] { storage.withLock { $0 } }
    func append(_ diagnostic: ActionDiagnostic) {
        storage.withLock { $0.append(diagnostic) }
    }
}

private final class RecordingKeySink: KeyEventSink, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (keys: [CGKeyCode](), media: [Int32]()))
    var keyCodes: [CGKeyCode] { state.withLock { $0.keys } }
    var mediaKeys: [Int32] { state.withLock { $0.media } }

    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {
        state.withLock { $0.keys.append(keyCode) }
    }

    func postSystemMediaKey(nxKeyType: Int32) {
        state.withLock { $0.media.append(nxKeyType) }
    }
}

private struct StubLayoutResolver: KeyCodeResolving, Sendable {
    let normal: [String: CGKeyCode]
    let withCommand: [String: CGKeyCode]

    func keyCode(for key: String, modifiers: [KeyModifier]) -> CGKeyCode? {
        let lower = key.lowercased()
        return modifiers.contains(.cmd) ? withCommand[lower] : normal[lower]
    }
}

private final class StubAudioController: SystemAudioControlling, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (volume: 0.5, muted: false))

    func currentVolume() -> Double { state.withLock { $0.volume } }
    func isMuted() -> Bool { state.withLock { $0.muted } }
    func setVolume(_ value: Double) { state.withLock { $0.volume = min(max(value, 0), 1) } }
    func adjustVolume(delta: Double) { state.withLock { $0.volume = min(max($0.volume + delta, 0), 1) } }
    func toggleMute() -> Bool {
        state.withLock { s in
            s.muted.toggle()
            return s.muted
        }
    }
}

private final class StubWatcherStateProvider: WatcherStateProviding, Sendable {
    func watcherWidgetStates(for profile: DeckProfile) -> [String: WidgetState] {
        ["btn-watcher": WidgetState(active: true, label: "ACTIVE")]
    }
}
