import ApplicationServices
import Foundation

public protocol ShiftNDispatching: Sendable {
    func dispatchShiftN(target: WatcherTargetInfo) async -> Bool
}

public final class SystemShiftNDispatcher: ShiftNDispatching, @unchecked Sendable {
    private let hotkeyExecutor: HotkeyExecutor
    private let appleScriptExecutor: any AppleScriptExecuting
    private let axTrustedProvider: @Sendable () -> Bool
    private let settleNanoseconds: UInt64

    public init(
        hotkeyExecutor: HotkeyExecutor,
        appleScriptExecutor: any AppleScriptExecuting = ProcessAppleScriptExecutor(),
        axTrustedProvider: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        settleNanoseconds: UInt64 = 150_000_000
    ) {
        self.hotkeyExecutor = hotkeyExecutor
        self.appleScriptExecutor = appleScriptExecutor
        self.axTrustedProvider = axTrustedProvider
        self.settleNanoseconds = settleNanoseconds
    }

    public func dispatchShiftN(target: WatcherTargetInfo) async -> Bool {
        // Without Accessibility trust CGEvent taps cannot be delivered; immediately fall through to OCR.
        guard axTrustedProvider() else {
            return false
        }

        let beforeSnapshot = await captureNavigationMarker(for: target)
        hotkeyExecutor.tapHotkey(key: "n", modifiers: [.shift], clientId: "watcher")

        do {
            try await Task.sleep(nanoseconds: settleNanoseconds)
        } catch {
            return false
        }
        guard !Task.isCancelled else {
            return false
        }

        let afterSnapshot = await captureNavigationMarker(for: target)
        guard let beforeSnapshot, let afterSnapshot else {
            return false
        }
        return beforeSnapshot != afterSnapshot && !afterSnapshot.isEmpty
    }

    private func captureNavigationMarker(for target: WatcherTargetInfo) async -> String? {
        if target.isChromium {
            let escapedBundle = ChromiumBridge.escapeForAppleScript(target.bundleId)
            let script = """
            tell application id "\(escapedBundle)"
                if (count of windows) is 0 then return ""
                set w to front window
                set wName to ""
                try
                    set wName to (name of w as string)
                end try
                set tabURL to ""
                try
                    set tabURL to (URL of active tab of w as string)
                end try
                return tabURL & "|" & wName
            end tell
            """
            if let output = try? await appleScriptExecutor.runAppleScript(script, timeout: 0.75) {
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != "|" {
                    return trimmed
                }
            }
        }

        if let axTitle = readFocusedWindowTitle(pid: target.pid), !axTitle.isEmpty {
            return axTitle
        }
        return target.windowTitle
    }

    private func readFocusedWindowTitle(pid: pid_t) -> String? {
        guard pid > 0, axTrustedProvider() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        var titleRef: CFTypeRef?
        let windowElement = focused as! AXUIElement
        guard AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleRef) == .success else {
            return nil
        }
        return titleRef as? String
    }
}

public struct NextEpisodeResolution: Sendable, Equatable {
    public var succeeded: Bool
    public var tier: WatcherTier?
    public var actionRecord: WatcherActionRecord?
    public var chromiumStatus: ChromiumBridgeStatus?
    public var screenStatus: ScreenWatcherStatus?
    public var blockedNonWhitelisted: Bool

    public init(
        succeeded: Bool,
        tier: WatcherTier? = nil,
        actionRecord: WatcherActionRecord? = nil,
        chromiumStatus: ChromiumBridgeStatus? = nil,
        screenStatus: ScreenWatcherStatus? = nil,
        blockedNonWhitelisted: Bool = false
    ) {
        self.succeeded = succeeded
        self.tier = tier
        self.actionRecord = actionRecord
        self.chromiumStatus = chromiumStatus
        self.screenStatus = screenStatus
        self.blockedNonWhitelisted = blockedNonWhitelisted
    }
}

/// Resolves "Next Episode" strictly in order:
/// 1. Chromium DOM selector (`ChromiumBridging`)
/// 2. `Shift+N` keyboard shortcut (`ShiftNDispatching`)
/// 3. Vision OCR `"Next"` / `"Next Ep"` / `"Next Episode"` in `.bottomRightSkip` ROI (whitelisted target required)
public final class NextEpisodeResolver: Sendable {
    private let chromiumBridge: any ChromiumBridging
    private let shiftNDispatcher: any ShiftNDispatching
    private let screenCapture: any ScreenCapturing
    private let screenWatcher: VisionScreenWatcher

    public init(
        chromiumBridge: any ChromiumBridging,
        shiftNDispatcher: any ShiftNDispatching,
        screenCapture: any ScreenCapturing,
        screenWatcher: VisionScreenWatcher
    ) {
        self.chromiumBridge = chromiumBridge
        self.shiftNDispatcher = shiftNDispatcher
        self.screenCapture = screenCapture
        self.screenWatcher = screenWatcher
    }

    public func resolve(
        target: WatcherTargetInfo?,
        config: WatcherConfiguration,
        currentChromiumStatus: ChromiumBridgeStatus = .idle,
        canDispatchClick: @escaping @Sendable () -> Bool = { true }
    ) async -> NextEpisodeResolution {
        guard let target, !Task.isCancelled, canDispatchClick() else {
            return NextEpisodeResolution(succeeded: false)
        }

        var updatedChromiumStatus: ChromiumBridgeStatus?
        var updatedScreenStatus: ScreenWatcherStatus?

        // Step 1: Chromium DOM Selector (requires whitelisted Chromium target)
        if target.isChromium,
           target.isWhitelisted,
           currentChromiumStatus != .automationDenied,
           currentChromiumStatus != .jsFromAppleEventsDisabled {
            do {
                let domResult = try await chromiumBridge.executePlaybackScript(
                    bundleId: target.bundleId,
                    preferredWindowTitle: target.windowTitle,
                    script: ChromiumDOMScripts.clickNextEpisodeScript()
                )
                updatedChromiumStatus = .ready
                if domResult.clickedNextEpisode {
                    let label = domResult.clickedLabel ?? "Next Episode"
                    let record = WatcherActionRecord(
                        kind: .nextEpisode,
                        summary: "DOM clicked \"\(label)\" in \(target.displayName)",
                        shortLabel: "NEXT EP",
                        tier: .tier1DOM,
                        targetBundleId: target.bundleId
                    )
                    return NextEpisodeResolution(
                        succeeded: true,
                        tier: .tier1DOM,
                        actionRecord: record,
                        chromiumStatus: .ready
                    )
                }
            } catch let error as ChromiumBridgeError {
                updatedChromiumStatus = error.status
            } catch {
                updatedChromiumStatus = .scriptError
            }
        }

        guard !Task.isCancelled, canDispatchClick() else {
            return NextEpisodeResolution(
                succeeded: false,
                chromiumStatus: updatedChromiumStatus,
                screenStatus: updatedScreenStatus
            )
        }

        // Step 2: Shift+N Keyboard Shortcut
        if await shiftNDispatcher.dispatchShiftN(target: target) {
            guard !Task.isCancelled, canDispatchClick() else {
                return NextEpisodeResolution(
                    succeeded: false,
                    chromiumStatus: updatedChromiumStatus,
                    screenStatus: updatedScreenStatus
                )
            }
            let record = WatcherActionRecord(
                kind: .nextEpisode,
                summary: "Triggered Next Episode (Shift+N) in \(target.displayName)",
                shortLabel: "NEXT EP",
                tier: .shortcut,
                targetBundleId: target.bundleId
            )
            return NextEpisodeResolution(
                succeeded: true,
                tier: .shortcut,
                actionRecord: record,
                chromiumStatus: updatedChromiumStatus
            )
        }

        guard !Task.isCancelled, canDispatchClick() else {
            return NextEpisodeResolution(
                succeeded: false,
                chromiumStatus: updatedChromiumStatus,
                screenStatus: updatedScreenStatus
            )
        }

        // Step 3: Vision OCR fallback in .bottomRightSkip ROI (strictly gated on whitelisted target)
        guard target.isWhitelisted else {
            let record = WatcherActionRecord(
                kind: .blockedNonWhitelisted,
                summary: "Blocked Next Episode OCR click on non-whitelisted app \(target.displayName)",
                shortLabel: "BLOCKED",
                tier: .tier2OCR,
                targetBundleId: target.bundleId
            )
            return NextEpisodeResolution(
                succeeded: false,
                actionRecord: record,
                chromiumStatus: updatedChromiumStatus,
                blockedNonWhitelisted: true
            )
        }

        guard screenCapture.isAuthorized() else {
            updatedScreenStatus = .screenRecordingDenied
            return NextEpisodeResolution(
                succeeded: false,
                chromiumStatus: updatedChromiumStatus,
                screenStatus: .screenRecordingDenied
            )
        }

        do {
            let frame = try await screenCapture.captureFrontmostWindowImage(
                bundleId: target.bundleId,
                windowTitle: target.windowTitle
            )
            updatedScreenStatus = .ready

            guard !Task.isCancelled, canDispatchClick() else {
                return NextEpisodeResolution(
                    succeeded: false,
                    chromiumStatus: updatedChromiumStatus,
                    screenStatus: updatedScreenStatus
                )
            }

            if let match = screenWatcher.findNextEpisodeTarget(frame: frame, config: config) {
                let clickOutcome = screenWatcher.clickMatch(
                    match,
                    target: target,
                    canDispatchClick: canDispatchClick
                )
                if clickOutcome.clicked {
                    return NextEpisodeResolution(
                        succeeded: true,
                        tier: .tier2OCR,
                        actionRecord: clickOutcome.actionRecord,
                        chromiumStatus: updatedChromiumStatus,
                        screenStatus: .ready
                    )
                }
            }
        } catch ScreenCaptureError.permissionDenied {
            updatedScreenStatus = .screenRecordingDenied
        } catch {
            updatedScreenStatus = .captureFailed
        }

        return NextEpisodeResolution(
            succeeded: false,
            chromiumStatus: updatedChromiumStatus,
            screenStatus: updatedScreenStatus
        )
    }
}
