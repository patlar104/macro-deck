import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation

// MARK: - Key Code Mapping & Injectable Sink

public enum KeyCodeMapper {
    public static func keyCode(for key: String) -> CGKeyCode? {
        switch key.lowercased() {
        case "a": return 0x00
        case "s": return 0x01
        case "d": return 0x02
        case "f": return 0x03
        case "h": return 0x04
        case "g": return 0x05
        case "z": return 0x06
        case "x": return 0x07
        case "c": return 0x08
        case "v": return 0x09
        case "b": return 0x0B
        case "q": return 0x0C
        case "w": return 0x0D
        case "e": return 0x0E
        case "r": return 0x0F
        case "y": return 0x10
        case "t": return 0x11
        case "1": return 0x12
        case "2": return 0x13
        case "3": return 0x14
        case "4": return 0x15
        case "6": return 0x16
        case "5": return 0x17
        case "=", "+": return 0x18
        case "9": return 0x19
        case "7": return 0x1A
        case "-": return 0x1B
        case "8": return 0x1C
        case "0": return 0x1D
        case "]": return 0x1E
        case "o": return 0x1F
        case "u": return 0x20
        case "[": return 0x21
        case "i": return 0x22
        case "p": return 0x23
        case "return", "enter": return 0x24
        case "l": return 0x25
        case "j": return 0x26
        case "'": return 0x27
        case "k": return 0x28
        case ";": return 0x29
        case "\\": return 0x2A
        case ",": return 0x2B
        case "/": return 0x2C
        case "n": return 0x2D
        case "m": return 0x2E
        case ".": return 0x2F
        case "tab": return 0x30
        case "space": return 0x31
        case "`": return 0x32
        case "delete", "backspace": return 0x33
        case "escape", "esc": return 0x35
        case "f5": return 0x60
        case "f6": return 0x61
        case "f7": return 0x62
        case "f3": return 0x63
        case "f8": return 0x64
        case "f9": return 0x65
        case "f11": return 0x67
        case "f10": return 0x6D
        case "f12": return 0x6F
        case "f4": return 0x76
        case "f2": return 0x78
        case "f1": return 0x7A
        case "left": return 0x7B
        case "right": return 0x7C
        case "down": return 0x7D
        case "up": return 0x7E
        default: return nil
        }
    }

    public static func modifierKeyCode(for modifier: KeyModifier) -> CGKeyCode {
        switch modifier {
        case .cmd: return 0x37
        case .shift: return 0x38
        case .opt: return 0x3A
        case .ctrl: return 0x3B
        case .fn: return 0x3F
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

public protocol KeyEventSink: Sendable {
    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags)
    func postSystemMediaKey(nxKeyType: Int32)
}

/// Live macOS CGEvent + NX_KEYTYPE poster.
public final class SystemKeyEventSink: KeyEventSink {
    public init() {}

    public func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isKeyDown) else {
            return
        }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    public func postSystemMediaKey(nxKeyType: Int32) {
        MediaKeyExecutor.post(nxKeyType: nxKeyType)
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

    public static func post(nxKeyType: Int32) {
        let postStep: (Bool) -> Void = { isDown in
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
                return
            }
            cgEvent.post(tap: .cghidEventTap)
        }
        postStep(true)
        postStep(false)
    }
}

// MARK: - HotkeyExecutor (with Stuck-Modifier Protection)

/// Tracks held modifier/key codes per client so disconnects, heartbeat timeouts,
/// or profile switches automatically synthesize `keyUp` and never leave macOS keys stuck.
public final class HotkeyExecutor: @unchecked Sendable {
    private let sink: KeyEventSink
    private let lock = NSLock()
    private var heldKeysByClient: [String: Set<CGKeyCode>] = [:]
    private var heldModifiersByClient: [String: Set<KeyModifier>] = [:]

    public init(sink: KeyEventSink = SystemKeyEventSink()) {
        self.sink = sink
    }

    public func tapHotkey(key: String, modifiers: [KeyModifier], clientId: String) {
        guard let code = KeyCodeMapper.keyCode(for: key) else { return }
        let activeHeldMods = lock.withLock { heldModifiersByClient[clientId] ?? [] }
        let combined = Array(Set(modifiers).union(activeHeldMods))
        let flags = KeyCodeMapper.eventFlags(for: combined)
        sink.postKey(keyCode: code, isKeyDown: true, flags: flags)
        sink.postKey(keyCode: code, isKeyDown: false, flags: flags)
    }

    public func holdModifiers(_ modifiers: [KeyModifier], clientId: String) {
        var toPress: [(CGKeyCode, CGEventFlags)] = []
        lock.withLock {
            var heldKeys = heldKeysByClient[clientId] ?? []
            var heldMods = heldModifiersByClient[clientId] ?? []
            for mod in modifiers {
                let code = KeyCodeMapper.modifierKeyCode(for: mod)
                if !heldKeys.contains(code) {
                    heldKeys.insert(code)
                    heldMods.insert(mod)
                    toPress.append((code, KeyCodeMapper.eventFlags(for: Array(heldMods))))
                }
            }
            heldKeysByClient[clientId] = heldKeys
            heldModifiersByClient[clientId] = heldMods
        }
        for (code, flags) in toPress {
            sink.postKey(keyCode: code, isKeyDown: true, flags: flags)
        }
    }

    public func releaseModifiers(_ modifiers: [KeyModifier], clientId: String) {
        var toRelease: [(CGKeyCode, CGEventFlags)] = []
        lock.withLock {
            var heldKeys = heldKeysByClient[clientId] ?? []
            var heldMods = heldModifiersByClient[clientId] ?? []
            for mod in modifiers {
                let code = KeyCodeMapper.modifierKeyCode(for: mod)
                if heldKeys.remove(code) != nil {
                    heldMods.remove(mod)
                    toRelease.append((code, KeyCodeMapper.eventFlags(for: Array(heldMods))))
                }
            }
            if heldKeys.isEmpty {
                heldKeysByClient.removeValue(forKey: clientId)
                heldModifiersByClient.removeValue(forKey: clientId)
            } else {
                heldKeysByClient[clientId] = heldKeys
                heldModifiersByClient[clientId] = heldMods
            }
        }
        for (code, flags) in toRelease {
            sink.postKey(keyCode: code, isKeyDown: false, flags: flags)
        }
    }

    public func releaseAllHeldKeys(for clientId: String) {
        let codesToRelease: [CGKeyCode] = lock.withLock {
            let codes = heldKeysByClient.removeValue(forKey: clientId) ?? []
            heldModifiersByClient.removeValue(forKey: clientId)
            return Array(codes)
        }
        for code in codesToRelease {
            sink.postKey(keyCode: code, isKeyDown: false, flags: [])
        }
    }

    public func releaseAllHeldKeys() {
        let allCodes: [CGKeyCode] = lock.withLock {
            let codes = heldKeysByClient.values.flatMap { $0 }
            heldKeysByClient.removeAll()
            heldModifiersByClient.removeAll()
            return codes
        }
        for code in allCodes {
            sink.postKey(keyCode: code, isKeyDown: false, flags: [])
        }
    }

    public func heldKeyCodes(for clientId: String) -> Set<CGKeyCode> {
        lock.withLock { heldKeysByClient[clientId] ?? [] }
    }
}

// MARK: - CoreAudio System Volume Controller

public protocol SystemAudioControlling: Sendable {
    func currentVolume() -> Double
    func isMuted() -> Bool
    func setVolume(_ value: Double)
    func adjustVolume(delta: Double)
    func toggleMute() -> Bool
}

public final class CoreAudioExecutor: SystemAudioControlling, @unchecked Sendable {
    public var onAudioStateChanged: (@Sendable (Double, Bool) -> Void)?

    private var monitoredDeviceId: AudioDeviceID = kAudioObjectUnknown
    private let listenerQueue = DispatchQueue(label: "com.macrodeck.coreaudio.listener")
    private var volumeBlock: AudioObjectPropertyListenerBlock?
    private var muteBlock: AudioObjectPropertyListenerBlock?

    public init() {}

    deinit {
        stopObserving()
    }

    public func startObserving() {
        stopObserving()
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return }
        monitoredDeviceId = deviceId

        let volBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.onAudioStateChanged?(self.currentVolume(), self.isMuted())
        }
        let mBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.onAudioStateChanged?(self.currentVolume(), self.isMuted())
        }
        volumeBlock = volBlock
        muteBlock = mBlock

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(deviceId, &volAddr, listenerQueue, volBlock)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(deviceId, &muteAddr, listenerQueue, mBlock)
    }

    public func stopObserving() {
        guard monitoredDeviceId != kAudioObjectUnknown else { return }
        if let volBlock = volumeBlock {
            var volAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(monitoredDeviceId, &volAddr, listenerQueue, volBlock)
        }
        if let mBlock = muteBlock {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(monitoredDeviceId, &muteAddr, listenerQueue, mBlock)
        }
        monitoredDeviceId = kAudioObjectUnknown
        volumeBlock = nil
        muteBlock = nil
    }

    public func currentVolume() -> Double {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return 0.5 }
        var volume: Float32 = 0.5
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceId, &address, 0, nil, &size, &volume)
        return status == noErr ? Double(min(max(volume, 0), 1)) : 0.5
    }

    public func isMuted() -> Bool {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceId, &address, 0, nil, &size, &muted)
        return status == noErr ? (muted != 0) : false
    }

    public func setVolume(_ value: Double) {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return }
        var clamped = Float32(min(max(value, 0.0), 1.0))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(deviceId, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &clamped)
    }

    public func adjustVolume(delta: Double) {
        setVolume(currentVolume() + delta)
    }

    @discardableResult
    public func toggleMute() -> Bool {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return false }
        let nextMuted = !isMuted()
        var val: UInt32 = nextMuted ? 1 : 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(deviceId, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
        return nextMuted
    }

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceId = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceId)
        return status == noErr ? deviceId : kAudioObjectUnknown
    }
}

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
public final class ActionRouter: @unchecked Sendable {
    public let hotkeyExecutor: HotkeyExecutor
    public let audioController: SystemAudioControlling
    private let keySink: KeyEventSink
    private let lock = NSLock()
    private var _allowShellCommands: Bool

    public var allowShellCommands: Bool {
        get { lock.withLock { _allowShellCommands } }
        set { lock.withLock { _allowShellCommands = newValue } }
    }

    public init(
        hotkeyExecutor: HotkeyExecutor = HotkeyExecutor(),
        audioController: SystemAudioControlling = CoreAudioExecutor(),
        keySink: KeyEventSink = SystemKeyEventSink(),
        allowShellCommands: Bool = false
    ) {
        self.hotkeyExecutor = hotkeyExecutor
        self.audioController = audioController
        self.keySink = keySink
        self._allowShellCommands = allowShellCommands
    }

    public func handle(
        event: ControlEventMessage,
        in profile: DeckProfile,
        clientId: String
    ) -> ActionExecutionResult {
        guard let widget = profile.widgets.first(where: { $0.id == event.widgetId }),
              widget.type != .unknown,
              let bindings = widget.bindings else {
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

        let bindingKey: String?
        let repeatCount: Int
        switch event.event {
        case .press:
            bindingKey = "press"
            repeatCount = 1
        case .release:
            bindingKey = "release"
            repeatCount = 1
        case .longPress:
            bindingKey = "longPress"
            repeatCount = 1
        case .centerPress:
            bindingKey = "centerPress"
            repeatCount = 1
        case .centerRelease:
            bindingKey = "centerRelease"
            repeatCount = 1
        case .sliderChange:
            bindingKey = "valueChange"
            repeatCount = 1
        case .dialStep:
            let delta = event.delta ?? 0
            if delta > 0 {
                bindingKey = "turnCW"
                repeatCount = min(abs(delta), 12)
            } else if delta < 0 {
                bindingKey = "turnCCW"
                repeatCount = min(abs(delta), 12)
            } else {
                bindingKey = nil
                repeatCount = 0
            }
        case .unknown:
            bindingKey = nil
            repeatCount = 0
        }

        guard let key = bindingKey, let action = bindings[key] else {
            return ActionExecutionResult()
        }

        return execute(action: action, event: event, widget: widget, profile: profile, repeatCount: repeatCount, clientId: clientId)
    }

    public func currentInitialState(for profile: DeckProfile) -> [String: WidgetState] {
        var states: [String: WidgetState] = [:]
        let vol = audioController.currentVolume()
        let muted = audioController.isMuted()
        for widget in profile.widgets {
            switch widget.config?.stateSource {
            case "system.volume":
                states[widget.id] = WidgetState(value: vol, muted: muted)
            case "system.mute":
                states[widget.id] = WidgetState(active: muted, muted: muted)
            default:
                break
            }
        }
        return states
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
            guard let key = action.key else { return ActionExecutionResult() }
            let mods = action.modifiers ?? []
            for _ in 0..<max(repeatCount, 1) {
                hotkeyExecutor.tapHotkey(key: key, modifiers: mods, clientId: clientId)
            }
            return ActionExecutionResult()

        case .modifierHold:
            let mods = action.modifiers ?? []
            hotkeyExecutor.holdModifiers(mods, clientId: clientId)
            return ActionExecutionResult(stateUpdates: [widget.id: WidgetState(active: true)])

        case .mediaKey:
            guard let mk = action.mediaKey else { return ActionExecutionResult() }
            let nx = MediaKeyExecutor.nxKeyType(for: mk)
            for _ in 0..<max(repeatCount, 1) {
                keySink.postSystemMediaKey(nxKeyType: nx)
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
            return ActionExecutionResult(stateUpdates: currentInitialState(for: profile))

        case .launchApp:
            if let bundleId = action.bundleId,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            return ActionExecutionResult()

        case .switchProfile:
            return ActionExecutionResult(switchToProfileId: action.profileId)

        case .shellCommand:
            guard allowShellCommands, let cmd = action.command, !cmd.isEmpty else {
                return ActionExecutionResult()
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", cmd]
            try? process.run()
            return ActionExecutionResult()

        case .unknown:
            return ActionExecutionResult()
        }
    }
}
