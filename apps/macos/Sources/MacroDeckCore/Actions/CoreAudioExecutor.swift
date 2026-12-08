import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - CoreAudio System Volume Controller

public protocol SystemAudioControlling: Sendable {
    func currentVolume() -> Double
    func isMuted() -> Bool
    func setVolume(_ value: Double)
    func adjustVolume(delta: Double)
    func toggleMute() -> Bool
}

public final class CoreAudioExecutor: SystemAudioControlling, Sendable {
    private final class ListenerBlockBox: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
        init(_ block: @escaping AudioObjectPropertyListenerBlock) {
            self.block = block
        }
    }

    private struct State: Sendable {
        var isObserving: Bool = false
        var monitoredDeviceId: AudioDeviceID = kAudioObjectUnknown
        var volumeBlock: ListenerBlockBox?
        var muteBlock: ListenerBlockBox?
        var defaultDeviceBlock: ListenerBlockBox?
        var onAudioStateChanged: (@Sendable (Double, Bool) -> Void)?
        var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)?
        var reportedErrorKeys: Set<String> = []
    }

    private let listenerQueue = DispatchQueue(label: "com.macrodeck.coreaudio.listener")
    private let state = OSAllocatedUnfairLock(initialState: State())

    public var onAudioStateChanged: (@Sendable (Double, Bool) -> Void)? {
        get { state.withLock { $0.onAudioStateChanged } }
        set { state.withLock { $0.onAudioStateChanged = newValue } }
    }

    public var onDiagnostic: (@Sendable (ActionDiagnostic) -> Void)? {
        get { state.withLock { $0.onDiagnostic } }
        set { state.withLock { $0.onDiagnostic = newValue } }
    }

    public init() {}

    deinit {
        stopObserving()
    }

    public func startObserving() {
        stopObserving()

        let defaultBlock = ListenerBlockBox { [weak self] _, _ in
            self?.rebindMonitoredOutputDevice(notifyState: true)
        }

        var defaultAddr = Self.globalAddress(kAudioHardwarePropertyDefaultOutputDevice)
        let defaultStatus = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            listenerQueue,
            defaultBlock.block
        )
        if defaultStatus != noErr {
            ActionLog.audio.warning("Failed to observe default output device changes (OSStatus=\(defaultStatus, privacy: .public))")
        }

        state.withLock { s in
            s.isObserving = true
            s.defaultDeviceBlock = (defaultStatus == noErr) ? defaultBlock : nil
        }

        listenerQueue.async { [weak self] in
            self?.rebindMonitoredOutputDevice(notifyState: false)
        }
    }

    public func stopObserving() {
        let detached: (AudioDeviceID, ListenerBlockBox?, ListenerBlockBox?, ListenerBlockBox?) = state.withLock { s in
            s.isObserving = false
            let result = (s.monitoredDeviceId, s.volumeBlock, s.muteBlock, s.defaultDeviceBlock)
            s.monitoredDeviceId = kAudioObjectUnknown
            s.volumeBlock = nil
            s.muteBlock = nil
            s.defaultDeviceBlock = nil
            return result
        }

        detachDeviceListeners(deviceId: detached.0, volumeBlock: detached.1, muteBlock: detached.2)

        if let defaultBlock = detached.3 {
            var defaultAddr = Self.globalAddress(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddr,
                listenerQueue,
                defaultBlock.block
            )
        }
    }

    public func currentVolume() -> Double {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return 0.5 }
        let (status, volume) = readProperty(
            deviceId: deviceId,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            defaultValue: Float32(0.5)
        )
        if status != noErr {
            ActionLog.audio.debug("Could not read volume for device \(deviceId, privacy: .public) (OSStatus=\(status, privacy: .public))")
            return 0.5
        }
        return Double(min(max(volume, 0), 1))
    }

    public func isMuted() -> Bool {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else { return false }
        let (status, muted) = readProperty(
            deviceId: deviceId,
            selector: kAudioDevicePropertyMute,
            defaultValue: UInt32(0)
        )
        if status != noErr {
            ActionLog.audio.debug("Could not read mute state for device \(deviceId, privacy: .public) (OSStatus=\(status, privacy: .public))")
            return false
        }
        return muted != 0
    }

    public func setVolume(_ value: Double) {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else {
            emitThrottledDiagnostic(
                key: "no-output-volume",
                severity: .warning,
                code: .coreAudioUnavailable,
                message: "No default macOS audio output device is available."
            )
            return
        }
        let selector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        guard isPropertySettable(deviceId: deviceId, selector: selector) else {
            emitThrottledDiagnostic(
                key: "not-settable-vol-\(deviceId)",
                severity: .warning,
                code: .coreAudioNotSettable,
                message: "Current macOS audio output device does not support software volume control."
            )
            return
        }
        let clamped = Float32(min(max(value, 0.0), 1.0))
        let status = writeProperty(deviceId: deviceId, selector: selector, value: clamped)
        if status != noErr {
            emitThrottledDiagnostic(
                key: "write-vol-\(deviceId)-\(status)",
                severity: .error,
                code: .coreAudioOperationFailed,
                message: "Failed to set system volume (CoreAudio status \(status))."
            )
        }
    }

    public func adjustVolume(delta: Double) {
        setVolume(currentVolume() + delta)
    }

    @discardableResult
    public func toggleMute() -> Bool {
        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else {
            emitThrottledDiagnostic(
                key: "no-output-mute",
                severity: .warning,
                code: .coreAudioUnavailable,
                message: "No default macOS audio output device is available."
            )
            return false
        }
        let selector = kAudioDevicePropertyMute
        guard isPropertySettable(deviceId: deviceId, selector: selector) else {
            emitThrottledDiagnostic(
                key: "not-settable-mute-\(deviceId)",
                severity: .warning,
                code: .coreAudioNotSettable,
                message: "Current macOS audio output device does not support mute control."
            )
            return false
        }
        let nextMuted = !isMuted()
        let status = writeProperty(deviceId: deviceId, selector: selector, value: UInt32(nextMuted ? 1 : 0))
        if status != noErr {
            emitThrottledDiagnostic(
                key: "write-mute-\(deviceId)-\(status)",
                severity: .error,
                code: .coreAudioOperationFailed,
                message: "Failed to toggle system mute (CoreAudio status \(status))."
            )
            return !nextMuted
        }
        return nextMuted
    }

    // MARK: - Device Observation Helpers

    private func rebindMonitoredOutputDevice(notifyState: Bool) {
        let old: (AudioDeviceID, ListenerBlockBox?, ListenerBlockBox?, Bool) = state.withLock { s in
            let prev = (s.monitoredDeviceId, s.volumeBlock, s.muteBlock, s.isObserving)
            s.monitoredDeviceId = kAudioObjectUnknown
            s.volumeBlock = nil
            s.muteBlock = nil
            s.reportedErrorKeys.removeAll()
            return prev
        }

        detachDeviceListeners(deviceId: old.0, volumeBlock: old.1, muteBlock: old.2)

        guard old.3 else { return }

        let deviceId = defaultOutputDeviceID()
        guard deviceId != kAudioObjectUnknown else {
            ActionLog.audio.info("Default audio output device is currently unavailable; waiting for next output device.")
            return
        }

        let stateChangedBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.notifyAudioStateChanged()
        }
        let volBox = ListenerBlockBox(stateChangedBlock)
        let muteBox = ListenerBlockBox(stateChangedBlock)

        var volAddr = Self.outputAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        let volStatus = AudioObjectAddPropertyListenerBlock(deviceId, &volAddr, listenerQueue, volBox.block)

        var muteAddr = Self.outputAddress(kAudioDevicePropertyMute)
        let muteStatus = AudioObjectAddPropertyListenerBlock(deviceId, &muteAddr, listenerQueue, muteBox.block)

        if volStatus != noErr {
            ActionLog.audio.debug("Volume listener unavailable on device \(deviceId, privacy: .public) (OSStatus=\(volStatus, privacy: .public))")
        }
        if muteStatus != noErr {
            ActionLog.audio.debug("Mute listener unavailable on device \(deviceId, privacy: .public) (OSStatus=\(muteStatus, privacy: .public))")
        }

        let (stillObserving, displaced): (Bool, (AudioDeviceID, ListenerBlockBox?, ListenerBlockBox?)) = state.withLock { s in
            guard s.isObserving else {
                return (false, (kAudioObjectUnknown, nil, nil))
            }
            let prev = (s.monitoredDeviceId, s.volumeBlock, s.muteBlock)
            s.monitoredDeviceId = deviceId
            s.volumeBlock = (volStatus == noErr) ? volBox : nil
            s.muteBlock = (muteStatus == noErr) ? muteBox : nil
            return (true, prev)
        }

        if !stillObserving {
            detachDeviceListeners(
                deviceId: deviceId,
                volumeBlock: (volStatus == noErr) ? volBox : nil,
                muteBlock: (muteStatus == noErr) ? muteBox : nil
            )
            return
        }
        detachDeviceListeners(deviceId: displaced.0, volumeBlock: displaced.1, muteBlock: displaced.2)

        if notifyState {
            notifyAudioStateChanged()
        }
    }

    private func detachDeviceListeners(
        deviceId: AudioDeviceID,
        volumeBlock: ListenerBlockBox?,
        muteBlock: ListenerBlockBox?
    ) {
        guard deviceId != kAudioObjectUnknown else { return }
        if let volumeBlock {
            var volAddr = Self.outputAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectRemovePropertyListenerBlock(deviceId, &volAddr, listenerQueue, volumeBlock.block)
        }
        if let muteBlock {
            var muteAddr = Self.outputAddress(kAudioDevicePropertyMute)
            AudioObjectRemovePropertyListenerBlock(deviceId, &muteAddr, listenerQueue, muteBlock.block)
        }
    }

    private func notifyAudioStateChanged() {
        let callback = state.withLock { $0.onAudioStateChanged }
        callback?(currentVolume(), isMuted())
    }

    private func emitThrottledDiagnostic(
        key: String,
        severity: ActionDiagnosticSeverity,
        code: ActionDiagnosticCode,
        message: String
    ) {
        let (isFirst, handler): (Bool, (@Sendable (ActionDiagnostic) -> Void)?) = state.withLock { s in
            guard s.reportedErrorKeys.insert(key).inserted else { return (false, nil) }
            return (true, s.onDiagnostic)
        }
        guard isFirst else { return }
        ActionLog.audio.warning("\(message, privacy: .public)")
        handler?(ActionDiagnostic(severity: severity, code: code, message: message))
    }

    // MARK: - CoreAudio Property Helpers

    private static func outputAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func isPropertySettable(deviceId: AudioDeviceID, selector: AudioObjectPropertySelector) -> Bool {
        var address = Self.outputAddress(selector)
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceId, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private func readProperty<T: BitwiseCopyable>(
        deviceId: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        defaultValue: T
    ) -> (OSStatus, T) {
        var value = defaultValue
        var size = UInt32(MemoryLayout<T>.size)
        var address = Self.outputAddress(selector)
        let status = withUnsafeMutableBytes(of: &value) { rawBuffer in
            AudioObjectGetPropertyData(deviceId, &address, 0, nil, &size, rawBuffer.baseAddress!)
        }
        return (status, value)
    }

    private func writeProperty<T: BitwiseCopyable>(
        deviceId: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        value: T
    ) -> OSStatus {
        var mutable = value
        var address = Self.outputAddress(selector)
        return withUnsafeBytes(of: &mutable) { rawBuffer in
            AudioObjectSetPropertyData(deviceId, &address, 0, nil, UInt32(MemoryLayout<T>.size), rawBuffer.baseAddress!)
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceId = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = Self.globalAddress(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceId)
        return status == noErr ? deviceId : kAudioObjectUnknown
    }
}
