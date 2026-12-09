import AVFoundation
import CoreHaptics
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var hapticsPlugin: CoreHapticsPlugin?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "com.macrodeck/haptics",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    let plugin = CoreHapticsPlugin()
    channel.setMethodCallHandler { call, result in
      plugin.handle(call, result: result)
    }
    self.hapticsPlugin = plugin
  }
}

/// Low-latency iOS Core Haptics bridge optimized for 60Hz+ rotary dial spins.
/// Pre-allocates reusable `CHHapticPatternPlayer` instances (including a 3-player ring
/// buffer for rapid dial detents) and modulates them dynamically with zero hot-path
/// pattern allocation:
/// - Base transient events use `intensity: 1.0, sharpness: 0.5`.
/// - `.hapticIntensityControl` is multiplicative (`0.0...1.0`).
/// - `.hapticSharpnessControl` is additive (`-1.0...1.0`), mapped to `0.05...0.50` so
///   effective sharpness spans `0.55...1.0` smoothly with angular velocity without clipping.
final class CoreHapticsPlugin: NSObject {
  private let queue = DispatchQueue(label: "com.macrodeck.haptics", qos: .userInteractive)
  private var engine: CHHapticEngine?
  private var isEngineStarted = false

  private var keyDownPlayer: CHHapticPatternPlayer?
  private var keyUpPlayer: CHHapticPatternPlayer?
  private var detentRing: [CHHapticPatternPlayer] = []
  private var detentRingIndex = 0
  private var accentDetentPlayer: CHHapticPatternPlayer?
  private var sliderTickRing: [CHHapticPatternPlayer] = []
  private var sliderTickIndex = 0
  private var sliderBoundaryPlayer: CHHapticPatternPlayer?
  private var profileSwitchPlayer: CHHapticPatternPlayer?

  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleWillEnterForeground),
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAudioInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: nil
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "warmUp":
      queue.async { [weak self] in
        let ok = self?.warmUp() ?? false
        DispatchQueue.main.async {
          result(ok)
        }
      }

    case "keyDown":
      let scale = Float((args["intensity"] as? Double) ?? 0.85)
      let isSoft = (args["profile"] as? String) == "soft_tap"
      result(nil)
      queue.async { [weak self] in
        self?.playKeyDown(intensityScale: scale, isSoft: isSoft)
      }

    case "keyUp":
      let scale = Float((args["intensity"] as? Double) ?? 0.85)
      result(nil)
      queue.async { [weak self] in
        self?.playKeyUp(intensityScale: scale)
      }

    case "dialDetent":
      let velocity = Float((args["velocity"] as? Double) ?? 0.5)
      let scale = Float((args["intensity"] as? Double) ?? 0.9)
      let isAccent = (args["isAccent"] as? Bool) ?? false
      result(nil)
      queue.async { [weak self] in
        self?.playDialDetent(velocity: velocity, intensityScale: scale, isAccent: isAccent)
      }

    case "sliderTick":
      let scale = Float((args["intensity"] as? Double) ?? 0.85)
      let isBoundary = (args["isBoundary"] as? Bool) ?? false
      let isCenter = (args["isCenterDetent"] as? Bool) ?? false
      result(nil)
      queue.async { [weak self] in
        self?.playSliderTick(intensityScale: scale, isBoundary: isBoundary, isCenterDetent: isCenter)
      }

    case "profileSwitch":
      result(nil)
      queue.async { [weak self] in
        self?.playProfileSwitch()
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @discardableResult
  private func warmUp() -> Bool {
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
      return false
    }

    if engine == nil {
      do {
        let eng = try CHHapticEngine()
        eng.playsHapticsOnly = true
        eng.isAutoShutdownEnabled = false
        eng.stoppedHandler = { [weak self] _ in
          self?.queue.async {
            self?.isEngineStarted = false
          }
        }
        eng.resetHandler = { [weak self] in
          self?.queue.async {
            self?.isEngineStarted = false
            self?.rebuildPlayersAndStart()
          }
        }
        self.engine = eng
      } catch {
        return false
      }
    }

    return rebuildPlayersAndStart()
  }

  @discardableResult
  private func rebuildPlayersAndStart() -> Bool {
    guard let engine else { return false }
    do {
      try engine.start()
      isEngineStarted = true

      // Base transient template: intensity 1.0 (multiplicative control), sharpness 0.5 (additive control)
      let baseTransient = try CHHapticPattern(
        events: [
          CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
              CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
              CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5),
            ],
            relativeTime: 0
          )
        ],
        parameters: []
      )

      keyDownPlayer = try engine.makePlayer(with: baseTransient)
      keyUpPlayer = try engine.makePlayer(with: baseTransient)
      detentRing = try (0..<3).map { _ in try engine.makePlayer(with: baseTransient) }
      detentRingIndex = 0
      accentDetentPlayer = try engine.makePlayer(with: baseTransient)
      sliderTickRing = try (0..<2).map { _ in try engine.makePlayer(with: baseTransient) }
      sliderTickIndex = 0
      sliderBoundaryPlayer = try engine.makePlayer(with: baseTransient)

      let switchPattern = try CHHapticPattern(
        events: [
          CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
              CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
              CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55),
            ],
            relativeTime: 0.0
          ),
          CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
              CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.85),
              CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85),
            ],
            relativeTime: 0.055
          ),
        ],
        parameters: []
      )
      profileSwitchPlayer = try engine.makePlayer(with: switchPattern)
      return true
    } catch {
      isEngineStarted = false
      return false
    }
  }

  private func ensureReady() -> Bool {
    if isEngineStarted && !detentRing.isEmpty { return true }
    return warmUp()
  }

  private func fire(player: CHHapticPatternPlayer?, intensityControl: Float, sharpnessDelta: Float) {
    guard let player else { return }
    let clampedIntensity = max(0.05, min(1.0, intensityControl))
    let clampedSharpnessDelta = max(-0.45, min(0.50, sharpnessDelta))
    let params = [
      CHHapticDynamicParameter(
        parameterID: .hapticIntensityControl,
        value: clampedIntensity,
        relativeTime: 0
      ),
      CHHapticDynamicParameter(
        parameterID: .hapticSharpnessControl,
        value: clampedSharpnessDelta,
        relativeTime: 0
      ),
    ]
    do {
      try player.sendParameters(params, atTime: CHHapticTimeImmediate)
      try player.start(atTime: CHHapticTimeImmediate)
    } catch {
      isEngineStarted = false
    }
  }

  private func playKeyDown(intensityScale: Float, isSoft: Bool) {
    guard ensureReady() else { return }
    let intensity = (isSoft ? 0.55 : 0.85) * intensityScale
    let sharpnessDelta: Float = isSoft ? 0.10 : 0.38 // base 0.5 -> 0.60 or 0.88
    fire(player: keyDownPlayer, intensityControl: intensity, sharpnessDelta: sharpnessDelta)
  }

  private func playKeyUp(intensityScale: Float) {
    guard ensureReady() else { return }
    let intensity = 0.35 * intensityScale
    let sharpnessDelta: Float = -0.15 // base 0.5 -> 0.35 softer release click
    fire(player: keyUpPlayer, intensityControl: intensity, sharpnessDelta: sharpnessDelta)
  }

  private func playDialDetent(velocity: Float, intensityScale: Float, isAccent: Bool) {
    guard ensureReady() else { return }
    let v = max(0.0, min(1.0, velocity))
    // Multiplicative intensityControl: 0.35...0.95 scaled by user intensity
    let intensity = (0.35 + v * 0.60) * intensityScale
    // Additive sharpnessControl: 0.05...0.50 added onto base 0.50 -> 0.55...1.00
    let sharpnessDelta = 0.05 + v * 0.45

    if isAccent {
      fire(
        player: accentDetentPlayer,
        intensityControl: min(1.0, intensity * 1.2),
        sharpnessDelta: min(0.50, sharpnessDelta + 0.10)
      )
    } else if !detentRing.isEmpty {
      let player = detentRing[detentRingIndex]
      detentRingIndex = (detentRingIndex + 1) % detentRing.count
      fire(player: player, intensityControl: intensity, sharpnessDelta: sharpnessDelta)
    }
  }

  private func playSliderTick(intensityScale: Float, isBoundary: Bool, isCenterDetent: Bool) {
    guard ensureReady() else { return }
    if isBoundary {
      // Heavy damped end-stop thud (base 0.5 - 0.28 = 0.22 sharpness)
      fire(player: sliderBoundaryPlayer, intensityControl: min(1.0, 0.95 * intensityScale), sharpnessDelta: -0.28)
    } else if isCenterDetent {
      // Crisp 50% center-detent click
      fire(player: accentDetentPlayer, intensityControl: 0.78 * intensityScale, sharpnessDelta: 0.35)
    } else if !sliderTickRing.isEmpty {
      let player = sliderTickRing[sliderTickIndex]
      sliderTickIndex = (sliderTickIndex + 1) % sliderTickRing.count
      fire(player: player, intensityControl: 0.40 * intensityScale, sharpnessDelta: 0.15)
    }
  }

  private func playProfileSwitch() {
    guard ensureReady(), let player = profileSwitchPlayer else { return }
    do {
      try player.start(atTime: CHHapticTimeImmediate)
    } catch {
      isEngineStarted = false
    }
  }

  @objc private func handleWillEnterForeground() {
    queue.async { [weak self] in
      guard let self, self.engine != nil else { return }
      self.rebuildPlayersAndStart()
    }
  }

  @objc private func handleAudioInterruption(_ notification: Notification) {
    guard let info = notification.userInfo,
          let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
    queue.async { [weak self] in
      guard let self else { return }
      if type == .began {
        self.isEngineStarted = false
      } else if type == .ended {
        self.rebuildPlayersAndStart()
      }
    }
  }
}
