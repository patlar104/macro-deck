import AppKit
import Foundation
import IssueReporting
import os

// MARK: - Watcher Protocols

public protocol WatcherActionHandling: AnyObject, Sendable {
    func dispatchWatcherCommand(_ command: WatcherCommand, playbackRate: Double?)
}

public protocol WatcherStateProviding: AnyObject, Sendable {
    func watcherWidgetStates(for profile: DeckProfile) -> [String: WidgetState]
}

public typealias WatcherBridging = WatcherActionHandling & WatcherStateProviding

// MARK: - Server-Side Action Router

public struct ActionExecutionResult: Sendable, Equatable {
    public var stateUpdates: [String: WidgetState]
    public var switchToProfileId: String?

    public init(stateUpdates: [String: WidgetState] = [:], switchToProfileId: String? = nil) {
        self.stateUpdates = stateUpdates
        self.switchToProfileId = switchToProfileId
    }
}

/// Strictly resolves `(profile, widgetId, controlEvent)` against local host bindings.
/// Mobile clients can never inject raw commands or keystrokes directly.
public final class ActionRouter: Sendable {
    public typealias AppLauncher = @Sendable (_ bundleId: String, _ widgetId: String, _ emit: @escaping @Sendable (ActionDiagnostic) -> Void) -> Void
    public typealias ShellRunner = @Sendable (_ command: String, _ widgetId: String, _ emit: @escaping @Sendable (ActionDiagnostic) -> Void) -> Void

    private struct State: Sendable {
        var allowShellCommands: Bool
        var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)?
    }

    public let hotkeyExecutor: HotkeyExecutor
    public let audioController: SystemAudioControlling
    private let overrideKeySink: KeyEventSink?
    private let watcherHandler: (any WatcherActionHandling)?
    private let watcherStateProvider: (any WatcherStateProviding)?
    private let appLauncher: AppLauncher
    private let shellRunner: ShellRunner
    private let state: OSAllocatedUnfairLock<State>

    public var allowShellCommands: Bool {
        get { state.withLock { $0.allowShellCommands } }
        set { state.withLock { $0.allowShellCommands = newValue } }
    }

    public var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? {
        get { state.withLock { $0.onDiagnostic } }
        set {
            state.withLock { $0.onDiagnostic = newValue }
            hotkeyExecutor.onDiagnostic = newValue
        }
    }

    public init(
        hotkeyExecutor: HotkeyExecutor = HotkeyExecutor(),
        audioController: SystemAudioControlling = CoreAudioExecutor(),
        keySink: KeyEventSink? = nil,
        allowShellCommands: Bool = false,
        watcherHandler: (any WatcherActionHandling)? = nil,
        watcherStateProvider: (any WatcherStateProviding)? = nil,
        onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? = nil,
        appLauncher: AppLauncher? = nil,
        shellRunner: ShellRunner? = nil
    ) {
        self.hotkeyExecutor = hotkeyExecutor
        self.audioController = audioController
        self.overrideKeySink = keySink
        self.watcherHandler = watcherHandler
        self.watcherStateProvider = watcherStateProvider
        self.appLauncher = appLauncher ?? Self.defaultLaunchApp
        self.shellRunner = shellRunner ?? Self.defaultRunShellCommand
        self.state = OSAllocatedUnfairLock(
            initialState: State(allowShellCommands: allowShellCommands, onDiagnostic: onDiagnostic)
        )
        if let onDiagnostic {
            hotkeyExecutor.onDiagnostic = onDiagnostic
        }
    }

    public func handle(
        event: ControlEventMessage,
        in profile: DeckProfile,
        clientId: String
    ) -> ActionExecutionResult {
        guard let widget = profile.widgets.first(where: { $0.id == event.widgetId }),
              widget.type != .unknown,
              let bindings = widget.bindings else {
            ActionLog.actions.debug("Ignored control event for unknown or unbound widgetId='\(event.widgetId, privacy: .public)'")
            return ActionExecutionResult()
        }

        // Special case: holdable modifier release cleans up held modifier even if only `press` binding is defined
        if event.event == .release,
           let pressAction = bindings["press"],
           pressAction.type == .modifierHold,
           let mods = pressAction.modifiers {
            hotkeyExecutor.releaseModifiers(mods, clientId: clientId)
            return ActionExecutionResult(stateUpdates: [widget.id: WidgetState(active: false)])
        }

        guard let (bindingKey, repeatCount) = Self.resolveBinding(for: event),
              let action = bindings[bindingKey] else {
            return ActionExecutionResult()
        }

        return execute(
            action: action,
            event: event,
            widget: widget,
            profile: profile,
            repeatCount: repeatCount,
            clientId: clientId
        )
    }

    public func audioWidgetStates(for profile: DeckProfile) -> [String: WidgetState] {
        var states: [String: WidgetState] = [:]
        var cachedAudio: (volume: Double, muted: Bool)?
        func currentAudio() -> (volume: Double, muted: Bool) {
            if let cachedAudio { return cachedAudio }
            let fetched = (audioController.currentVolume(), audioController.isMuted())
            cachedAudio = fetched
            return fetched
        }
        for widget in profile.widgets {
            switch widget.config?.stateSource {
            case "system.volume":
                let audio = currentAudio()
                states[widget.id] = WidgetState(value: audio.volume, muted: audio.muted)
            case "system.mute":
                let audio = currentAudio()
                states[widget.id] = WidgetState(active: audio.muted, muted: audio.muted)
            default:
                break
            }
        }
        return states
    }

    public func currentInitialState(for profile: DeckProfile) -> [String: WidgetState] {
        var states = audioWidgetStates(for: profile)
        if let watcherStates = watcherStateProvider?.watcherWidgetStates(for: profile) {
            for (widgetId, widgetState) in watcherStates {
                states[widgetId] = widgetState
            }
        }
        return states
    }

    // MARK: - Private Resolution & Execution

    private static func resolveBinding(for event: ControlEventMessage) -> (key: String, repeatCount: Int)? {
        switch event.event {
        case .press: return ("press", 1)
        case .release: return ("release", 1)
        case .longPress: return ("longPress", 1)
        case .centerPress: return ("centerPress", 1)
        case .centerRelease: return ("centerRelease", 1)
        case .sliderChange: return ("valueChange", 1)
        case .dialStep:
            let delta = event.delta ?? 0
            if delta > 0 { return ("turnCW", min(abs(delta), 12)) }
            if delta < 0 { return ("turnCCW", min(abs(delta), 12)) }
            return nil
        case .unknown:
            return nil
        }
    }

    private func execute(
        action: DeckAction,
        event: ControlEventMessage,
        widget: DeckWidget,
        profile: DeckProfile,
        repeatCount: Int,
        clientId: String
    ) -> ActionExecutionResult {
        switch action.type {
        case .hotkey:
            guard let key = action.key, !key.isEmpty else {
                reportIssue("Hotkey action on widget '\(widget.id)' is missing required 'key'.")
                return ActionExecutionResult()
            }
            let mods = action.modifiers ?? []
            for _ in 0..<max(repeatCount, 1) {
                hotkeyExecutor.tapHotkey(key: key, modifiers: mods, clientId: clientId, widgetId: widget.id)
            }
            return ActionExecutionResult()

        case .modifierHold:
            let mods = action.modifiers ?? []
            hotkeyExecutor.holdModifiers(mods, clientId: clientId)
            return ActionExecutionResult(stateUpdates: [widget.id: WidgetState(active: true)])

        case .mediaKey:
            guard let mk = action.mediaKey else {
                reportIssue("Media key action on widget '\(widget.id)' is missing required 'mediaKey'.")
                return ActionExecutionResult()
            }
            let nx = MediaKeyExecutor.nxKeyType(for: mk)
            for _ in 0..<max(repeatCount, 1) {
                if let overrideKeySink {
                    overrideKeySink.postSystemMediaKey(nxKeyType: nx)
                } else {
                    hotkeyExecutor.postMediaKey(mk)
                }
            }
            return ActionExecutionResult()

        case .systemVolume:
            switch action.volumeMode ?? .set {
            case .set:
                if let value = event.value {
                    audioController.setVolume(value)
                }
            case .delta:
                let step = action.volumeStep ?? 0.04
                let signed = Double(event.delta ?? 1) * step
                audioController.adjustVolume(delta: signed)
            case .toggleMute:
                _ = audioController.toggleMute()
            }
            return ActionExecutionResult(stateUpdates: audioWidgetStates(for: profile))

        case .launchApp:
            guard let bundleId = action.bundleId, !bundleId.isEmpty else {
                reportIssue("Launch app action on widget '\(widget.id)' is missing required 'bundleId'.")
                return ActionExecutionResult()
            }
            appLauncher(bundleId, widget.id) { [weak self] diagnostic in
                self?.emitDiagnostic(diagnostic)
            }
            return ActionExecutionResult()

        case .switchProfile:
            guard let profileId = action.profileId, !profileId.isEmpty else {
                reportIssue("Switch profile action on widget '\(widget.id)' is missing required 'profileId'.")
                return ActionExecutionResult()
            }
            return ActionExecutionResult(switchToProfileId: profileId)

        case .shellCommand:
            guard let cmd = action.command, !cmd.isEmpty else {
                reportIssue("Shell command action on widget '\(widget.id)' is missing required 'command'.")
                return ActionExecutionResult()
            }
            guard allowShellCommands else {
                ActionLog.actions.warning("Blocked shell command on widgetId='\(widget.id, privacy: .public)' because Allow Shell Actions is disabled.")
                emitDiagnostic(ActionDiagnostic(
                    severity: .warning,
                    code: .shellCommandsDisabled,
                    message: "Shell command blocked: enable 'Allow Shell Actions' in the Macro Deck menu bar.",
                    widgetId: widget.id
                ))
                return ActionExecutionResult()
            }
            shellRunner(cmd, widget.id) { [weak self] diagnostic in
                self?.emitDiagnostic(diagnostic)
            }
            return ActionExecutionResult()

        case .watcherControl:
            guard let watcherCommand = action.watcherCommand else {
                reportIssue("Watcher control action on widget '\(widget.id)' is missing required 'watcherCommand'.")
                return ActionExecutionResult()
            }
            guard let watcherHandler else {
                reportIssue("ActionRouter received watcherControl '\(watcherCommand.rawValue)' on widget '\(widget.id)' but no watcherHandler is wired.")
                return ActionExecutionResult()
            }
            watcherHandler.dispatchWatcherCommand(watcherCommand, playbackRate: action.playbackRate)
            return ActionExecutionResult(stateUpdates: currentInitialState(for: profile))

        case .unknown:
            return ActionExecutionResult()
        }
    }

    private func emitDiagnostic(_ diagnostic: ActionDiagnostic) {
        let handler = state.withLock { $0.onDiagnostic }
        handler?(diagnostic)
    }

    // MARK: - Default Host Side-Effect Runners

    private static let maxCapturedStderrBytes = 4096
    private static let shellIOQueue = DispatchQueue(label: "com.macrodeck.actions.shell-io", qos: .utility)

    private struct ShellStderrState: Sendable {
        var data = Data()
        var closed = false
    }

    private static func drainNonBlocking(
        fd: Int32,
        into state: OSAllocatedUnfairLock<ShellStderrState>,
        limit: Int
    ) -> Bool {
        var temp = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = Darwin.read(fd, &temp, temp.count)
            if count > 0 {
                let chunk = Array(temp.prefix(count))
                state.withLock { s in
                    let remaining = limit - s.data.count
                    if remaining > 0 {
                        s.data.append(contentsOf: chunk.prefix(remaining))
                    }
                }
            } else if count == 0 {
                return true
            } else if errno == EINTR {
                continue
            } else {
                return false
            }
        }
    }

    private static func defaultLaunchApp(
        bundleId: String,
        widgetId: String,
        emit: @escaping @Sendable (ActionDiagnostic) -> Void
    ) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            ActionLog.actions.warning("App not found for bundleId='\(bundleId, privacy: .public)' widgetId='\(widgetId, privacy: .public)'")
            emit(ActionDiagnostic(
                severity: .warning,
                code: .appNotFound,
                message: "App '\(bundleId)' could not be found on this Mac.",
                widgetId: widgetId
            ))
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            guard let error else { return }
            ActionLog.actions.error("Failed to launch bundleId='\(bundleId, privacy: .public)' widgetId='\(widgetId, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            emit(ActionDiagnostic(
                severity: .error,
                code: .appLaunchFailed,
                message: "Could not launch '\(bundleId)': \(error.localizedDescription)",
                widgetId: widgetId
            ))
        }
    }

    private static func defaultRunShellCommand(
        command: String,
        widgetId: String,
        emit: @escaping @Sendable (ActionDiagnostic) -> Void
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let stderrReadHandle = stderrPipe.fileHandleForReading
        let stderrWriteHandle = stderrPipe.fileHandleForWriting
        let fd = stderrReadHandle.fileDescriptor
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let stderrState = OSAllocatedUnfairLock(initialState: ShellStderrState())
        let limit = maxCapturedStderrBytes
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: shellIOQueue)

        readSource.setEventHandler {
            guard !stderrState.withLock({ $0.closed }) else { return }
            let reachedEOF = Self.drainNonBlocking(fd: fd, into: stderrState, limit: limit)
            if reachedEOF {
                readSource.cancel()
            }
        }
        readSource.setCancelHandler {
            stderrState.withLock { $0.closed = true }
            try? stderrReadHandle.close()
        }

        process.terminationHandler = { terminated in
            let status = terminated.terminationStatus
            shellIOQueue.async {
                if !stderrState.withLock({ $0.closed }) {
                    _ = Self.drainNonBlocking(fd: fd, into: stderrState, limit: limit)
                    readSource.cancel()
                }
                guard status != 0 else { return }

                let captured = stderrState.withLock { $0.data }
                let stderrText = String(decoding: captured, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                ActionLog.actions.error(
                    "Shell command failed widgetId='\(widgetId, privacy: .public)' status=\(status, privacy: .public) stderr='\(stderrText, privacy: .private)'"
                )
                emit(ActionDiagnostic(
                    severity: .error,
                    code: .shellCommandFailed,
                    message: "Shell command exited with status \(status).",
                    widgetId: widgetId
                ))
            }
        }

        readSource.resume()
        do {
            try process.run()
            try? stderrWriteHandle.close()
        } catch {
            readSource.cancel()
            try? stderrWriteHandle.close()
            ActionLog.actions.error(
                "Failed to spawn shell command widgetId='\(widgetId, privacy: .public)': \(error.localizedDescription, privacy: .public)"
            )
            emit(ActionDiagnostic(
                severity: .error,
                code: .shellCommandFailed,
                message: "Could not start shell command: \(error.localizedDescription)",
                widgetId: widgetId
            ))
        }
    }
}
