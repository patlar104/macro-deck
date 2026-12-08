import CoreGraphics
import Foundation
import IssueReporting
import os

// MARK: - HotkeyExecutor (with Stuck-Modifier Protection)

/// Tracks held modifiers per client so disconnects, heartbeat timeouts,
/// or profile switches automatically synthesize `keyUp` and never leave macOS keys stuck.
public final class HotkeyExecutor: Sendable {
    private struct State: Sendable {
        var heldModifiersByClient: [String: Set<KeyModifier>] = [:]
        var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)?
    }

    internal let sink: KeyEventSink
    private let keyCodeResolver: any KeyCodeResolving
    private let state: OSAllocatedUnfairLock<State>

    public var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? {
        get { state.withLock { $0.onDiagnostic } }
        set {
            state.withLock { $0.onDiagnostic = newValue }
            if let systemSink = sink as? SystemKeyEventSink {
                systemSink.onDiagnostic = newValue
            }
        }
    }

    public init(
        sink: KeyEventSink = SystemKeyEventSink(),
        keyCodeResolver: any KeyCodeResolving = StaticKeyCodeResolver(),
        onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? = nil
    ) {
        self.sink = sink
        self.keyCodeResolver = keyCodeResolver
        self.state = OSAllocatedUnfairLock(initialState: State(onDiagnostic: onDiagnostic))
        if let systemSink = sink as? SystemKeyEventSink, let onDiagnostic {
            systemSink.onDiagnostic = onDiagnostic
        }
    }

    public func tapHotkey(key: String, modifiers: [KeyModifier], clientId: String, widgetId: String? = nil) {
        let activeHeldMods = state.withLock { $0.heldModifiersByClient[clientId] ?? [] }
        let combined = Array(Set(modifiers).union(activeHeldMods))
        guard let code = keyCodeResolver.keyCode(for: key, modifiers: combined) else {
            ActionLog.hotkeys.warning("Unmapped hotkey key='\(key, privacy: .public)' widgetId='\(widgetId ?? "", privacy: .public)'")
            let handler = state.withLock { $0.onDiagnostic }
            handler?(ActionDiagnostic(
                severity: .warning,
                code: .unmappedKey,
                message: "Unrecognized key '\(key)' in hotkey binding.",
                widgetId: widgetId
            ))
            return
        }
        let flags = KeyCodeMapper.eventFlags(for: combined)
        sink.postKey(keyCode: code, isKeyDown: true, flags: flags)
        sink.postKey(keyCode: code, isKeyDown: false, flags: flags)
    }

    public func postMediaKey(_ mediaKey: MediaKeyType) {
        let nx = MediaKeyExecutor.nxKeyType(for: mediaKey)
        sink.postSystemMediaKey(nxKeyType: nx)
    }

    public func holdModifiers(_ modifiers: [KeyModifier], clientId: String) {
        guard !clientId.isEmpty else {
            reportIssue("HotkeyExecutor.holdModifiers called with an empty clientId; refusing to track modifiers without an owner.")
            return
        }
        let toPress: [(CGKeyCode, CGEventFlags)] = state.withLock { s in
            var heldMods = s.heldModifiersByClient[clientId] ?? []
            var events: [(CGKeyCode, CGEventFlags)] = []
            for mod in modifiers where heldMods.insert(mod).inserted {
                let code = KeyCodeMapper.modifierKeyCode(for: mod)
                events.append((code, KeyCodeMapper.eventFlags(for: Array(heldMods))))
            }
            if !heldMods.isEmpty {
                s.heldModifiersByClient[clientId] = heldMods
            }
            return events
        }
        for (code, flags) in toPress {
            sink.postKey(keyCode: code, isKeyDown: true, flags: flags)
        }
    }

    public func releaseModifiers(_ modifiers: [KeyModifier], clientId: String) {
        let toRelease: [(CGKeyCode, CGEventFlags)] = state.withLock { s in
            guard var heldMods = s.heldModifiersByClient[clientId] else { return [] }
            var events: [(CGKeyCode, CGEventFlags)] = []
            for mod in modifiers where heldMods.remove(mod) != nil {
                let code = KeyCodeMapper.modifierKeyCode(for: mod)
                events.append((code, KeyCodeMapper.eventFlags(for: Array(heldMods))))
            }
            if heldMods.isEmpty {
                s.heldModifiersByClient.removeValue(forKey: clientId)
            } else {
                s.heldModifiersByClient[clientId] = heldMods
            }
            return events
        }
        for (code, flags) in toRelease {
            sink.postKey(keyCode: code, isKeyDown: false, flags: flags)
        }
    }

    public func releaseAllHeldKeys(for clientId: String) {
        let codesToRelease: [CGKeyCode] = state.withLock { s in
            guard let mods = s.heldModifiersByClient.removeValue(forKey: clientId) else { return [] }
            return mods.map(KeyCodeMapper.modifierKeyCode(for:))
        }
        for code in codesToRelease {
            sink.postKey(keyCode: code, isKeyDown: false, flags: [])
        }
    }

    public func releaseAllHeldKeys() {
        let allCodes: [CGKeyCode] = state.withLock { s in
            let codes = s.heldModifiersByClient.values
                .flatMap { $0 }
                .map(KeyCodeMapper.modifierKeyCode(for:))
            s.heldModifiersByClient.removeAll()
            return codes
        }
        for code in allCodes {
            sink.postKey(keyCode: code, isKeyDown: false, flags: [])
        }
    }

    public func heldKeyCodes(for clientId: String) -> Set<CGKeyCode> {
        state.withLock { s in
            guard let mods = s.heldModifiersByClient[clientId] else { return [] }
            return Set(mods.map(KeyCodeMapper.modifierKeyCode(for:)))
        }
    }
}
