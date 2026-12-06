import Foundation

// MARK: - Profile & Widget Models (v1)

public struct DeckProfile: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion: String
    public var id: String
    public var name: String
    public var icon: String?
    public var isDefault: Bool?
    public var matchRules: MatchRules?
    public var grid: DeckGridSpec
    public var widgets: [DeckWidget]

    public init(
        schemaVersion: String = "1.0",
        id: String,
        name: String,
        icon: String? = nil,
        isDefault: Bool? = false,
        matchRules: MatchRules? = nil,
        grid: DeckGridSpec = DeckGridSpec(columns: 4, rows: 6, orientation: .portrait),
        widgets: [DeckWidget] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.icon = icon
        self.isDefault = isDefault
        self.matchRules = matchRules
        self.grid = grid
        self.widgets = widgets
    }

    /// Returns a copy with all server-side action bindings stripped so mobile clients
    /// never receive host commands, hotkeys, or shell strings.
    public func clientSanitized() -> DeckProfile {
        var copy = self
        copy.widgets = widgets.map { widget in
            var w = widget
            w.bindings = nil
            return w
        }
        return copy
    }

    public func summary() -> ProfileSummary {
        ProfileSummary(id: id, name: name, icon: icon)
    }
}

public struct ProfileSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var icon: String?

    public init(id: String, name: String, icon: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
    }
}

public struct MatchRules: Codable, Sendable, Equatable {
    public var bundleIds: [String]
    public var windowTitleRegex: String?
    public var priority: Int

    public init(bundleIds: [String] = [], windowTitleRegex: String? = nil, priority: Int = 0) {
        self.bundleIds = bundleIds
        self.windowTitleRegex = windowTitleRegex
        self.priority = priority
    }
}

public struct DeckGridSpec: Codable, Sendable, Equatable {
    public var columns: Int
    public var rows: Int
    public var orientation: DeckOrientation?

    public init(columns: Int = 4, rows: Int = 6, orientation: DeckOrientation? = .portrait) {
        self.columns = columns
        self.rows = rows
        self.orientation = orientation
    }
}

public enum DeckOrientation: String, Codable, Sendable, Equatable {
    case portrait
    case landscape
}

public struct DeckWidget: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var type: WidgetType
    public var col: Int
    public var row: Int
    public var colSpan: Int
    public var rowSpan: Int
    public var style: WidgetStyle
    public var haptic: HapticSpec
    public var config: WidgetConfig?
    public var bindings: [String: DeckAction]?

    public init(
        id: String,
        type: WidgetType,
        col: Int,
        row: Int,
        colSpan: Int = 1,
        rowSpan: Int = 1,
        style: WidgetStyle,
        haptic: HapticSpec,
        config: WidgetConfig? = nil,
        bindings: [String: DeckAction]? = nil
    ) {
        self.id = id
        self.type = type
        self.col = col
        self.row = row
        self.colSpan = colSpan
        self.rowSpan = rowSpan
        self.style = style
        self.haptic = haptic
        self.config = config
        self.bindings = bindings
    }
}

public enum WidgetType: String, Codable, Sendable, Equatable, CaseIterable {
    case button
    case toggle
    case rotaryDial = "rotary_dial"
    case slider
}

public struct WidgetStyle: Codable, Sendable, Equatable {
    public var label: String
    public var sublabel: String?
    public var icon: String?
    public var accentColor: String
    public var material: WidgetMaterial

    public init(
        label: String,
        sublabel: String? = nil,
        icon: String? = nil,
        accentColor: String = "#F59E0B",
        material: WidgetMaterial = .matte
    ) {
        self.label = label
        self.sublabel = sublabel
        self.icon = icon
        self.accentColor = accentColor
        self.material = material
    }
}

public enum WidgetMaterial: String, Codable, Sendable, Equatable, CaseIterable {
    case matte
    case anodized
    case translucent
}

public struct HapticSpec: Codable, Sendable, Equatable {
    public var profile: HapticProfile
    public var intensity: Double?

    public init(profile: HapticProfile, intensity: Double? = 0.85) {
        self.profile = profile
        self.intensity = intensity
    }
}

public enum HapticProfile: String, Codable, Sendable, Equatable, CaseIterable {
    case mechanicalClick = "mechanical_click"
    case softTap = "soft_tap"
    case heavyDetent = "heavy_detent"
    case fineDetent = "fine_detent"
    case rubberFader = "rubber_fader"
}

public struct WidgetConfig: Codable, Sendable, Equatable {
    public var detentsPerRevolution: Int?
    public var hasCenterButton: Bool?
    public var continuous: Bool?
    public var orientation: SliderOrientation?
    public var min: Double?
    public var max: Double?
    public var stepCount: Int?
    public var centerDetent: Bool?
    public var stateSource: String?
    public var holdable: Bool?

    public init(
        detentsPerRevolution: Int? = nil,
        hasCenterButton: Bool? = nil,
        continuous: Bool? = nil,
        orientation: SliderOrientation? = nil,
        min: Double? = nil,
        max: Double? = nil,
        stepCount: Int? = nil,
        centerDetent: Bool? = nil,
        stateSource: String? = nil,
        holdable: Bool? = nil
    ) {
        self.detentsPerRevolution = detentsPerRevolution
        self.hasCenterButton = hasCenterButton
        self.continuous = continuous
        self.orientation = orientation
        self.min = min
        self.max = max
        self.stepCount = stepCount
        self.centerDetent = centerDetent
        self.stateSource = stateSource
        self.holdable = holdable
    }
}

public enum SliderOrientation: String, Codable, Sendable, Equatable {
    case vertical
    case horizontal
}

public struct DeckAction: Codable, Sendable, Equatable {
    public var type: ActionType
    public var key: String?
    public var modifiers: [KeyModifier]?
    public var mediaKey: MediaKeyType?
    public var volumeMode: VolumeMode?
    public var volumeStep: Double?
    public var bundleId: String?
    public var profileId: String?
    public var command: String?

    public init(
        type: ActionType,
        key: String? = nil,
        modifiers: [KeyModifier]? = nil,
        mediaKey: MediaKeyType? = nil,
        volumeMode: VolumeMode? = nil,
        volumeStep: Double? = nil,
        bundleId: String? = nil,
        profileId: String? = nil,
        command: String? = nil
    ) {
        self.type = type
        self.key = key
        self.modifiers = modifiers
        self.mediaKey = mediaKey
        self.volumeMode = volumeMode
        self.volumeStep = volumeStep
        self.bundleId = bundleId
        self.profileId = profileId
        self.command = command
    }
}

public enum ActionType: String, Codable, Sendable, Equatable, CaseIterable {
    case hotkey
    case modifierHold
    case mediaKey
    case systemVolume
    case launchApp
    case switchProfile
    case shellCommand
}

public enum KeyModifier: String, Codable, Sendable, Equatable, CaseIterable {
    case cmd
    case shift
    case opt
    case ctrl
    case fn
}

public enum MediaKeyType: String, Codable, Sendable, Equatable, CaseIterable {
    case playPause
    case next
    case previous
    case mute
    case volumeUp
    case volumeDown
}

public enum VolumeMode: String, Codable, Sendable, Equatable, CaseIterable {
    case set
    case delta
    case toggleMute
}

// MARK: - Wire Protocol Messages (v1)

public struct ActiveAppInfo: Codable, Sendable, Equatable {
    public var bundleId: String
    public var name: String
    public var windowTitle: String?

    public init(bundleId: String, name: String, windowTitle: String? = nil) {
        self.bundleId = bundleId
        self.name = name
        self.windowTitle = windowTitle
    }
}

public struct WidgetState: Codable, Sendable, Equatable {
    public var active: Bool?
    public var value: Double?
    public var muted: Bool?
    public var label: String?
    public var sublabel: String?

    public init(
        active: Bool? = nil,
        value: Double? = nil,
        muted: Bool? = nil,
        label: String? = nil,
        sublabel: String? = nil
    ) {
        self.active = active
        self.value = value
        self.muted = muted
        self.label = label
        self.sublabel = sublabel
    }
}

public enum ControlEventKind: String, Codable, Sendable, Equatable {
    case press
    case release
    case longPress = "long_press"
    case dialStep = "dial_step"
    case centerPress = "center_press"
    case centerRelease = "center_release"
    case sliderChange = "slider_change"
}

public enum ProfileActivateReason: String, Codable, Sendable, Equatable {
    case initialSync = "initial_sync"
    case contextSwitch = "context_switch"
    case manualSelect = "manual_select"
    case profileEdited = "profile_edited"
}

public enum AuthErrorCode: String, Codable, Sendable, Equatable {
    case invalidCode = "invalid_code"
    case expiredCode = "expired_code"
    case invalidToken = "invalid_token"
    case unauthenticated
    case protocolError = "protocol_error"
}

public enum ClientPlatform: String, Codable, Sendable, Equatable {
    case ios
    case android
    case other
}

public struct AuthPairMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.pair"
    public var clientId: String
    public var deviceName: String
    public var platform: ClientPlatform
    public var pairingCode: String

    public init(clientId: String, deviceName: String, platform: ClientPlatform, pairingCode: String) {
        self.clientId = clientId
        self.deviceName = deviceName
        self.platform = platform
        self.pairingCode = pairingCode
    }
}

public struct AuthPairedMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.paired"
    public var hostId: String
    public var hostName: String
    public var deviceToken: String

    public init(hostId: String, hostName: String, deviceToken: String) {
        self.hostId = hostId
        self.hostName = hostName
        self.deviceToken = deviceToken
    }
}

public struct AuthHelloMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.hello"
    public var clientId: String
    public var deviceName: String
    public var platform: ClientPlatform
    public var deviceToken: String

    public init(clientId: String, deviceName: String, platform: ClientPlatform, deviceToken: String) {
        self.clientId = clientId
        self.deviceName = deviceName
        self.platform = platform
        self.deviceToken = deviceToken
    }
}

public struct AuthOkMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.ok"
    public var hostId: String
    public var hostName: String

    public init(hostId: String, hostName: String) {
        self.hostId = hostId
        self.hostName = hostName
    }
}

public struct AuthErrorMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.error"
    public var code: AuthErrorCode
    public var message: String

    public init(code: AuthErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ProfileActivateMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "profile.activate"
    public var reason: ProfileActivateReason
    public var activeApp: ActiveAppInfo?
    public var availableProfiles: [ProfileSummary]?
    public var profile: DeckProfile
    public var initialState: [String: WidgetState]?

    public init(
        reason: ProfileActivateReason,
        activeApp: ActiveAppInfo? = nil,
        availableProfiles: [ProfileSummary]? = nil,
        profile: DeckProfile,
        initialState: [String: WidgetState]? = nil
    ) {
        self.reason = reason
        self.activeApp = activeApp
        self.availableProfiles = availableProfiles
        self.profile = profile.clientSanitized()
        self.initialState = initialState
    }
}

public struct ProfileSelectMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "profile.select"
    public var profileId: String
    public var pin: Bool?

    public init(profileId: String, pin: Bool? = false) {
        self.profileId = profileId
        self.pin = pin
    }
}

public struct ControlEventMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "control.event"
    public var widgetId: String
    public var event: ControlEventKind
    public var delta: Int?
    public var value: Double?
    public var velocity: Double?
    public var ts: Int64

    public init(
        widgetId: String,
        event: ControlEventKind,
        delta: Int? = nil,
        value: Double? = nil,
        velocity: Double? = nil,
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.widgetId = widgetId
        self.event = event
        self.delta = delta
        self.value = value
        self.velocity = velocity
        self.ts = ts
    }
}

public struct StatePatchMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "state.patch"
    public var updates: [String: WidgetState]

    public init(updates: [String: WidgetState]) {
        self.updates = updates
    }
}

public struct HapticPreviewMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "haptic.preview"
    public var profile: HapticProfile
    public var intensity: Double?

    public init(profile: HapticProfile, intensity: Double? = 0.9) {
        self.profile = profile
        self.intensity = intensity
    }
}

public struct HeartbeatMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String
    public var ts: Int64

    public init(type: String, ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.type = type
        self.ts = ts
    }
}

public enum InboundClientMessage: Sendable, Equatable {
    case authPair(AuthPairMessage)
    case authHello(AuthHelloMessage)
    case controlEvent(ControlEventMessage)
    case profileSelect(ProfileSelectMessage)
    case ping(HeartbeatMessage)
    case pong(HeartbeatMessage)

    private struct Envelope: Decodable {
        let v: Int
        let type: String
    }

    public static func decode(from data: Data) throws -> InboundClientMessage {
        let decoder = JSONDecoder()
        let env = try decoder.decode(Envelope.self, from: data)
        guard env.v == 1 else {
            throw ProtocolDecodeError.unsupportedVersion(env.v)
        }
        switch env.type {
        case "auth.pair":
            return .authPair(try decoder.decode(AuthPairMessage.self, from: data))
        case "auth.hello":
            return .authHello(try decoder.decode(AuthHelloMessage.self, from: data))
        case "control.event":
            return .controlEvent(try decoder.decode(ControlEventMessage.self, from: data))
        case "profile.select":
            return .profileSelect(try decoder.decode(ProfileSelectMessage.self, from: data))
        case "ping":
            return .ping(try decoder.decode(HeartbeatMessage.self, from: data))
        case "pong":
            return .pong(try decoder.decode(HeartbeatMessage.self, from: data))
        default:
            throw ProtocolDecodeError.unknownType(env.type)
        }
    }
}

public enum ProtocolDecodeError: Error, LocalizedError, Equatable {
    case unsupportedVersion(Int)
    case unknownType(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let v): return "Unsupported protocol version: \(v)"
        case .unknownType(let t): return "Unknown message type: \(t)"
        }
    }
}
