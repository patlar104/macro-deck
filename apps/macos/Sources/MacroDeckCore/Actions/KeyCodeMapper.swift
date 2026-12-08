import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
@preconcurrency import Sauce

// MARK: - Key Code Mapping & Layout-Aware Resolver

public enum KeyCodeMapper {
    private static let keyCodes: [String: CGKeyCode] = [
        "a": CGKeyCode(kVK_ANSI_A),
        "s": CGKeyCode(kVK_ANSI_S),
        "d": CGKeyCode(kVK_ANSI_D),
        "f": CGKeyCode(kVK_ANSI_F),
        "h": CGKeyCode(kVK_ANSI_H),
        "g": CGKeyCode(kVK_ANSI_G),
        "z": CGKeyCode(kVK_ANSI_Z),
        "x": CGKeyCode(kVK_ANSI_X),
        "c": CGKeyCode(kVK_ANSI_C),
        "v": CGKeyCode(kVK_ANSI_V),
        "b": CGKeyCode(kVK_ANSI_B),
        "q": CGKeyCode(kVK_ANSI_Q),
        "w": CGKeyCode(kVK_ANSI_W),
        "e": CGKeyCode(kVK_ANSI_E),
        "r": CGKeyCode(kVK_ANSI_R),
        "y": CGKeyCode(kVK_ANSI_Y),
        "t": CGKeyCode(kVK_ANSI_T),
        "1": CGKeyCode(kVK_ANSI_1),
        "2": CGKeyCode(kVK_ANSI_2),
        "3": CGKeyCode(kVK_ANSI_3),
        "4": CGKeyCode(kVK_ANSI_4),
        "6": CGKeyCode(kVK_ANSI_6),
        "5": CGKeyCode(kVK_ANSI_5),
        "=": CGKeyCode(kVK_ANSI_Equal),
        "+": CGKeyCode(kVK_ANSI_Equal),
        "9": CGKeyCode(kVK_ANSI_9),
        "7": CGKeyCode(kVK_ANSI_7),
        "-": CGKeyCode(kVK_ANSI_Minus),
        "8": CGKeyCode(kVK_ANSI_8),
        "0": CGKeyCode(kVK_ANSI_0),
        "]": CGKeyCode(kVK_ANSI_RightBracket),
        "o": CGKeyCode(kVK_ANSI_O),
        "u": CGKeyCode(kVK_ANSI_U),
        "[": CGKeyCode(kVK_ANSI_LeftBracket),
        "i": CGKeyCode(kVK_ANSI_I),
        "p": CGKeyCode(kVK_ANSI_P),
        "return": CGKeyCode(kVK_Return),
        "enter": CGKeyCode(kVK_Return),
        "l": CGKeyCode(kVK_ANSI_L),
        "j": CGKeyCode(kVK_ANSI_J),
        "'": CGKeyCode(kVK_ANSI_Quote),
        "k": CGKeyCode(kVK_ANSI_K),
        ";": CGKeyCode(kVK_ANSI_Semicolon),
        "\\": CGKeyCode(kVK_ANSI_Backslash),
        ",": CGKeyCode(kVK_ANSI_Comma),
        "/": CGKeyCode(kVK_ANSI_Slash),
        "n": CGKeyCode(kVK_ANSI_N),
        "m": CGKeyCode(kVK_ANSI_M),
        ".": CGKeyCode(kVK_ANSI_Period),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space),
        "`": CGKeyCode(kVK_ANSI_Grave),
        "delete": CGKeyCode(kVK_Delete),
        "backspace": CGKeyCode(kVK_Delete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete),
        "escape": CGKeyCode(kVK_Escape),
        "esc": CGKeyCode(kVK_Escape),
        "home": CGKeyCode(kVK_Home),
        "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown),
        "f1": CGKeyCode(kVK_F1),
        "f2": CGKeyCode(kVK_F2),
        "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4),
        "f5": CGKeyCode(kVK_F5),
        "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7),
        "f8": CGKeyCode(kVK_F8),
        "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10),
        "f11": CGKeyCode(kVK_F11),
        "f12": CGKeyCode(kVK_F12),
        "f13": CGKeyCode(kVK_F13),
        "f14": CGKeyCode(kVK_F14),
        "f15": CGKeyCode(kVK_F15),
        "f16": CGKeyCode(kVK_F16),
        "f17": CGKeyCode(kVK_F17),
        "f18": CGKeyCode(kVK_F18),
        "f19": CGKeyCode(kVK_F19),
        "f20": CGKeyCode(kVK_F20),
        "left": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow),
        "down": CGKeyCode(kVK_DownArrow),
        "up": CGKeyCode(kVK_UpArrow)
    ]

    public static var allKeyNames: [String] {
        Array(keyCodes.keys)
    }

    public static func keyCode(for key: String) -> CGKeyCode? {
        keyCodes[key.lowercased()]
    }

    public static func modifierKeyCode(for modifier: KeyModifier) -> CGKeyCode {
        switch modifier {
        case .cmd: return CGKeyCode(kVK_Command)
        case .shift: return CGKeyCode(kVK_Shift)
        case .opt: return CGKeyCode(kVK_Option)
        case .ctrl: return CGKeyCode(kVK_Control)
        case .fn: return CGKeyCode(kVK_Function)
        }
    }

    public static func eventFlags(for modifiers: [KeyModifier]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod {
            case .cmd: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .opt: flags.insert(.maskAlternate)
            case .ctrl: flags.insert(.maskControl)
            case .fn: flags.insert(.maskSecondaryFn)
            }
        }
        return flags
    }
}

public protocol KeyCodeResolving: Sendable {
    func keyCode(for key: String, modifiers: [KeyModifier]) -> CGKeyCode?
}

/// Deterministic ANSI US-QWERTY keycode resolver (default for unit tests).
public struct StaticKeyCodeResolver: KeyCodeResolving, Sendable {
    public init() {}

    public func keyCode(for key: String, modifiers: [KeyModifier]) -> CGKeyCode? {
        KeyCodeMapper.keyCode(for: key)
    }
}

/// Thread-safe, `@MainActor`-synced keyboard layout resolver backed by `Clipy/Sauce`.
/// All Carbon TIS queries happen exclusively on `@MainActor`, while lookups from any thread
/// (including background watcher tasks) read an immutable lock-protected snapshot.
public final class SauceKeyCodeResolver: KeyCodeResolving, Sendable {
    private final class ObserverTokenBox: @unchecked Sendable {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) {
            self.token = token
        }
    }

    private struct Snapshot: Sendable {
        var normal: [String: CGKeyCode] = [:]
        var withCommand: [String: CGKeyCode] = [:]
        var hasLoaded: Bool = false
        var observers: [ObserverTokenBox] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    public init() {}

    deinit {
        let tokens = state.withLock { s -> [ObserverTokenBox] in
            let current = s.observers
            s.observers.removeAll()
            return current
        }
        for box in tokens {
            NotificationCenter.default.removeObserver(box.token)
        }
    }

    @MainActor
    public func startObserving() {
        stopObserving()
        refreshFromActiveLayout()

        let names: [NSNotification.Name] = [
            .SauceSelectedKeyboardKeyCodesChanged,
            .SauceSelectedKeyboardInputSourceChanged
        ]
        let tokens = names.map { name in
            ObserverTokenBox(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.refreshFromActiveLayout()
                    }
                }
            )
        }
        state.withLock { $0.observers = tokens }
    }

    @MainActor
    public func stopObserving() {
        let tokens = state.withLock { s -> [ObserverTokenBox] in
            let current = s.observers
            s.observers.removeAll()
            return current
        }
        for box in tokens {
            NotificationCenter.default.removeObserver(box.token)
        }
    }

    @MainActor
    public func refreshFromActiveLayout() {
        var normalMap: [String: CGKeyCode] = [:]
        var cmdMap: [String: CGKeyCode] = [:]
        let sauce = Sauce.shared

        for name in KeyCodeMapper.allKeyNames {
            guard let qwerty = KeyCodeMapper.keyCode(for: name) else { continue }
            if let sauceKey = Key(QWERTYKeyCode: Int(qwerty)) {
                normalMap[name] = sauce.keyCode(for: sauceKey, modifiers: .none)
                cmdMap[name] = sauce.keyCode(for: sauceKey, modifiers: .cocoa(.command))
            } else {
                normalMap[name] = qwerty
                cmdMap[name] = qwerty
            }
        }

        let resolvedNormal = normalMap
        let resolvedCmd = cmdMap
        state.withLock { s in
            s.normal = resolvedNormal
            s.withCommand = resolvedCmd
            s.hasLoaded = true
        }
        ActionLog.hotkeys.debug("Refreshed Sauce keyboard layout keycode cache (\(resolvedNormal.count, privacy: .public) keys)")
    }

    public func keyCode(for key: String, modifiers: [KeyModifier]) -> CGKeyCode? {
        let normalized = key.lowercased()
        let usesCommand = modifiers.contains(.cmd)
        return state.withLock { s in
            guard s.hasLoaded else {
                return KeyCodeMapper.keyCode(for: normalized)
            }
            return usesCommand ? s.withCommand[normalized] : s.normal[normalized]
        }
    }
}

// MARK: - Injectable Key Event Sink

public protocol KeyEventSink: Sendable {
    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags)
    func postSystemMediaKey(nxKeyType: Int32)
}

/// Live macOS CGEvent + NX_KEYTYPE poster with Accessibility trust checks and diagnostics.
public final class SystemKeyEventSink: KeyEventSink, Sendable {
    public typealias KeyPoster = @Sendable (_ keyCode: CGKeyCode, _ isKeyDown: Bool, _ flags: CGEventFlags) -> Bool
    public typealias MediaKeyPoster = @Sendable (_ nxKeyType: Int32) -> Bool

    private struct State: Sendable {
        var didWarnAccessibility: Bool = false
        var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let accessibilityChecker: @Sendable () -> Bool
    private let keyPoster: KeyPoster
    private let mediaKeyPoster: MediaKeyPoster

    public var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? {
        get { state.withLock { $0.onDiagnostic } }
        set { state.withLock { $0.onDiagnostic = newValue } }
    }

    public init(
        accessibilityChecker: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? = nil,
        keyPoster: KeyPoster? = nil,
        mediaKeyPoster: MediaKeyPoster? = nil
    ) {
        self.accessibilityChecker = accessibilityChecker
        self.keyPoster = keyPoster ?? Self.defaultPostKey
        self.mediaKeyPoster = mediaKeyPoster ?? { MediaKeyExecutor.post(nxKeyType: $0) }
        self.state = OSAllocatedUnfairLock(initialState: State(onDiagnostic: onDiagnostic))
    }

    public func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {
        warnIfAccessibilityUntrusted()
        if !keyPoster(keyCode, isKeyDown, flags) {
            ActionLog.hotkeys.error("Failed to create CGEvent for virtualKey=\(keyCode, privacy: .public) down=\(isKeyDown, privacy: .public)")
            emitDiagnostic(
                severity: .error,
                code: .keyEventCreationFailed,
                message: "Could not synthesize key event (virtualKey \(keyCode))."
            )
        }
    }

    public func postSystemMediaKey(nxKeyType: Int32) {
        warnIfAccessibilityUntrusted()
        if !mediaKeyPoster(nxKeyType) {
            ActionLog.hotkeys.error("Failed to synthesize system media key nxKeyType=\(nxKeyType, privacy: .public)")
            emitDiagnostic(
                severity: .error,
                code: .keyEventCreationFailed,
                message: "Could not synthesize media key event (\(nxKeyType))."
            )
        }
    }

    private static func defaultPostKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isKeyDown) else {
            return false
        }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        return true
    }

    private func warnIfAccessibilityUntrusted() {
        if accessibilityChecker() {
            state.withLock { $0.didWarnAccessibility = false }
            return
        }
        let shouldWarn: Bool = state.withLock { s in
            guard !s.didWarnAccessibility else { return false }
            s.didWarnAccessibility = true
            return true
        }
        if shouldWarn {
            ActionLog.hotkeys.warning("Accessibility permission is not granted; macOS may drop synthetic keystrokes.")
            emitDiagnostic(
                severity: .warning,
                code: .accessibilityNotTrusted,
                message: "Accessibility permission is not granted; keystrokes may be ignored by macOS."
            )
        }
    }

    private func emitDiagnostic(severity: ActionDiagnosticSeverity, code: ActionDiagnosticCode, message: String) {
        let handler = state.withLock { $0.onDiagnostic }
        handler?(ActionDiagnostic(severity: severity, code: code, message: message))
    }
}

// MARK: - MediaKeyExecutor (Isolated NX_KEYTYPE bit-packing)

public enum MediaKeyExecutor {
    // Values from IOKit/hidsystem/ev_keymap.h
    public static let nxKeyTypeSoundUp: Int32 = 0
    public static let nxKeyTypeSoundDown: Int32 = 1
    public static let nxKeyTypeMute: Int32 = 7
    public static let nxKeyTypePlay: Int32 = 16
    public static let nxKeyTypeNext: Int32 = 17
    public static let nxKeyTypePrevious: Int32 = 18

    public static func nxKeyType(for mediaKey: MediaKeyType) -> Int32 {
        switch mediaKey {
        case .playPause: return nxKeyTypePlay
        case .next: return nxKeyTypeNext
        case .previous: return nxKeyTypePrevious
        case .mute: return nxKeyTypeMute
        case .volumeUp: return nxKeyTypeSoundUp
        case .volumeDown: return nxKeyTypeSoundDown
        }
    }

    /// Exact `data1` bit-packing required by macOS NSSystemDefined (subtype 8) media events:
    /// bits 16..31 = NX_KEYTYPE, bits 8..15 = 0x0A (key down) or 0x0B (key up).
    public static func packData1(keyCode: Int32, isKeyDown: Bool) -> Int {
        let stateFlags: Int = isKeyDown ? 0x0A00 : 0x0B00
        return (Int(keyCode) << 16) | stateFlags
    }

    @discardableResult
    public static func post(nxKeyType: Int32) -> Bool {
        let postStep: (Bool) -> Bool = { isDown in
            let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xA00 : 0xB00)
            let data1 = packData1(keyCode: nxKeyType, isKeyDown: isDown)
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ), let cgEvent = event.cgEvent else {
                return false
            }
            cgEvent.post(tap: .cghidEventTap)
            return true
        }
        let downPosted = postStep(true)
        let upPosted = postStep(false)
        return downPosted && upPosted
    }
}
