import Foundation

// MARK: - Protocol Constants & Capabilities

public enum MacroDeckProtocol: Sendable {
    public static let currentVersion: Int = 1
    public static let minSupportedVersion: Int = 1
    public static let v1BaselineCapabilities: [String] = [
        "profile_sync",
        "context_switch",
        "live_feedback",
        "macros",
        "haptic_preview",
    ]
    public static let defaultSupportedCapabilities: [String] = [
        "profile_sync",
        "context_switch",
        "live_feedback",
        "macros",
        "haptic_preview",
        "tolerant_grid",
    ]

    public static func isVersionRangeCompatible(
        localMin: Int,
        localMax: Int,
        remoteMin: Int,
        remoteMax: Int
    ) -> Bool {
        guard localMin >= 1, localMax >= localMin,
              remoteMin >= 1, remoteMax >= remoteMin else {
            return false
        }
        return localMin <= remoteMax && remoteMin <= localMax
    }

    public static func negotiate(
        hostMin: Int,
        hostMax: Int,
        hostCapabilities: [String],
        clientMin: Int,
        clientMax: Int,
        clientCapabilities: [String]?
    ) -> (version: Int, capabilities: Set<String>)? {
        guard isVersionRangeCompatible(
            localMin: hostMin,
            localMax: hostMax,
            remoteMin: clientMin,
            remoteMax: clientMax
        ) else {
            return nil
        }
        let negotiatedVersion = min(clientMax, hostMax)
        let clientCaps = Set(clientCapabilities ?? v1BaselineCapabilities)
        let negotiatedCaps = clientCaps.intersection(Set(hostCapabilities))
        return (negotiatedVersion, negotiatedCaps)
    }
}

// MARK: - Tolerant Decoding Helpers

private struct DiscardDecodable: Decodable {
    init(from decoder: Decoder) throws {}
}

/// Decodes an array element-by-element, skipping malformed items without failing the whole collection.
public struct LossyDecodableArray<Element: Decodable>: Decodable {
    public let elements: [Element]

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                decoded.append(item)
            } else {
                _ = try? container.decode(DiscardDecodable.self)
            }
        }
        self.elements = decoded
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}

private func decodeLossyArray<Element: Decodable, K: CodingKey>(
    _ type: Element.Type,
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> [Element] {
    decodeLossyArrayIfPresent(type, from: container, forKey: key) ?? []
}

private func decodeLossyArrayIfPresent<Element: Decodable, K: CodingKey>(
    _ type: Element.Type,
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> [Element]? {
    guard container.contains(key),
          (try? container.decodeNil(forKey: key)) == false,
          var arr = try? container.nestedUnkeyedContainer(forKey: key) else {
        return nil
    }
    var result: [Element] = []
    while !arr.isAtEnd {
        if let item = try? arr.decode(Element.self) {
            result.append(item)
        } else {
            _ = try? arr.decode(DiscardDecodable.self)
        }
    }
    return result
}

private func decodeLossyDictionaryIfPresent<Value: Decodable, K: CodingKey>(
    _ type: Value.Type,
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> [String: Value]? {
    guard container.contains(key),
          (try? container.decodeNil(forKey: key)) == false,
          let nested = try? container.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key) else {
        return nil
    }
    var parsed: [String: Value] = [:]
    for entryKey in nested.allKeys {
        if let val = try? nested.decode(Value.self, forKey: entryKey) {
            parsed[entryKey.stringValue] = val
        }
    }
    return parsed
}

private func decodeLossyStringArray<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> [String] {
    decodeLossyArray(String.self, from: container, forKey: key)
}

private func decodeLossyStringArrayIfPresent<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> [String]? {
    decodeLossyArrayIfPresent(String.self, from: container, forKey: key)
}

// MARK: - Profile & Widget Models (v1+)

public struct DeckProfile: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion: String
    public var id: String
    public var name: String
    public var icon: String?
    public var isDefault: Bool?
    public var matchRules: MatchRules?
    public var grid: DeckGridSpec
    public var widgets: [DeckWidget]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, icon, isDefault, matchRules, grid, widgets
    }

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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decodeIfPresent(String.self, forKey: .schemaVersion)) ?? "1.0"
        self.id = try container.decode(String.self, forKey: .id)
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.icon = try? container.decodeIfPresent(String.self, forKey: .icon)
        self.isDefault = try? container.decodeIfPresent(Bool.self, forKey: .isDefault)
        self.matchRules = try? container.decodeIfPresent(MatchRules.self, forKey: .matchRules)
        self.grid = (try? container.decodeIfPresent(DeckGridSpec.self, forKey: .grid)) ?? DeckGridSpec()
        self.widgets = decodeLossyArray(DeckWidget.self, from: container, forKey: .widgets)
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

    private enum CodingKeys: String, CodingKey {
        case id, name, icon
    }

    public init(id: String, name: String, icon: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.icon = try? container.decodeIfPresent(String.self, forKey: .icon)
    }
}

public struct MatchRules: Codable, Sendable, Equatable {
    public var bundleIds: [String]
    public var windowTitleRegex: String?
    public var priority: Int

    private enum CodingKeys: String, CodingKey {
        case bundleIds, windowTitleRegex, priority
    }

    public init(bundleIds: [String] = [], windowTitleRegex: String? = nil, priority: Int = 0) {
        self.bundleIds = bundleIds
        self.windowTitleRegex = windowTitleRegex
        self.priority = priority
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleIds = decodeLossyStringArray(from: container, forKey: .bundleIds)
        self.windowTitleRegex = try? container.decodeIfPresent(String.self, forKey: .windowTitleRegex)
        self.priority = (try? container.decodeIfPresent(Int.self, forKey: .priority)) ?? 0
    }
}

public struct DeckGridSpec: Codable, Sendable, Equatable {
    public var columns: Int
    public var rows: Int
    public var orientation: DeckOrientation?

    private enum CodingKeys: String, CodingKey {
        case columns, rows, orientation
    }

    public init(columns: Int = 4, rows: Int = 6, orientation: DeckOrientation? = .portrait) {
        self.columns = columns
        self.rows = rows
        self.orientation = orientation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.columns = max(1, (try? container.decodeIfPresent(Int.self, forKey: .columns)) ?? 4)
        self.rows = max(1, (try? container.decodeIfPresent(Int.self, forKey: .rows)) ?? 6)
        self.orientation = try? container.decodeIfPresent(DeckOrientation.self, forKey: .orientation)
    }
}

public enum DeckOrientation: String, Codable, Sendable, Equatable {
    case portrait
    case landscape

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = DeckOrientation(rawValue: raw) ?? .portrait
    }
}

public struct DeckWidget: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var type: WidgetType
    public var rawType: String?
    public var col: Int
    public var row: Int
    public var colSpan: Int
    public var rowSpan: Int
    public var style: WidgetStyle
    public var haptic: HapticSpec
    public var config: WidgetConfig?
    public var bindings: [String: DeckAction]?

    private enum CodingKeys: String, CodingKey {
        case id, type, col, row, colSpan, rowSpan, style, haptic, config, bindings
    }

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
        bindings: [String: DeckAction]? = nil,
        rawType: String? = nil
    ) {
        self.id = id
        self.type = type
        self.rawType = rawType
        self.col = col
        self.row = row
        self.colSpan = colSpan
        self.rowSpan = rowSpan
        self.style = style
        self.haptic = haptic
        self.config = config
        self.bindings = bindings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = try container.decode(String.self, forKey: .id)
        guard !decodedId.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .id,
                in: container,
                debugDescription: "Widget id must not be empty"
            )
        }
        self.id = decodedId

        let rawTypeStr = try? container.decodeIfPresent(String.self, forKey: .type)
        if let rawTypeStr, let known = WidgetType(rawValue: rawTypeStr), known != .unknown {
            self.type = known
            self.rawType = nil
        } else {
            self.type = .unknown
            self.rawType = (rawTypeStr == WidgetType.unknown.rawValue) ? nil : rawTypeStr
        }

        self.col = max(0, (try? container.decodeIfPresent(Int.self, forKey: .col)) ?? 0)
        self.row = max(0, (try? container.decodeIfPresent(Int.self, forKey: .row)) ?? 0)
        self.colSpan = max(1, (try? container.decodeIfPresent(Int.self, forKey: .colSpan)) ?? 1)
        self.rowSpan = max(1, (try? container.decodeIfPresent(Int.self, forKey: .rowSpan)) ?? 1)
        self.style = (try? container.decodeIfPresent(WidgetStyle.self, forKey: .style)) ?? WidgetStyle(label: "")
        self.haptic = (try? container.decodeIfPresent(HapticSpec.self, forKey: .haptic)) ?? HapticSpec(profile: .mechanicalClick)
        self.config = try? container.decodeIfPresent(WidgetConfig.self, forKey: .config)
        self.bindings = decodeLossyDictionaryIfPresent(DeckAction.self, from: container, forKey: .bindings)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        let encodedType = (type == .unknown) ? (rawType ?? WidgetType.unknown.rawValue) : type.rawValue
        try container.encode(encodedType, forKey: .type)
        try container.encode(col, forKey: .col)
        try container.encode(row, forKey: .row)
        try container.encode(colSpan, forKey: .colSpan)
        try container.encode(rowSpan, forKey: .rowSpan)
        try container.encode(style, forKey: .style)
        try container.encode(haptic, forKey: .haptic)
        try container.encodeIfPresent(config, forKey: .config)
        try container.encodeIfPresent(bindings, forKey: .bindings)
    }
}

public enum WidgetType: String, Codable, Sendable, Equatable, CaseIterable {
    case button
    case toggle
    case rotaryDial = "rotary_dial"
    case slider
    case unknown

    public static var editableCases: [WidgetType] {
        [.button, .toggle, .rotaryDial, .slider]
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = WidgetType(rawValue: raw) ?? .unknown
    }
}

public struct WidgetStyle: Codable, Sendable, Equatable {
    public var label: String
    public var sublabel: String?
    public var icon: String?
    public var accentColor: String
    public var material: WidgetMaterial

    private enum CodingKeys: String, CodingKey {
        case label, sublabel, icon, accentColor, material
    }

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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.label = (try? container.decodeIfPresent(String.self, forKey: .label)) ?? ""
        self.sublabel = try? container.decodeIfPresent(String.self, forKey: .sublabel)
        self.icon = try? container.decodeIfPresent(String.self, forKey: .icon)
        self.accentColor = (try? container.decodeIfPresent(String.self, forKey: .accentColor)) ?? "#F59E0B"
        self.material = (try? container.decodeIfPresent(WidgetMaterial.self, forKey: .material)) ?? .matte
    }
}

public enum WidgetMaterial: String, Codable, Sendable, Equatable, CaseIterable {
    case matte
    case anodized
    case translucent

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = WidgetMaterial(rawValue: raw) ?? .matte
    }
}

public struct HapticSpec: Codable, Sendable, Equatable {
    public var profile: HapticProfile
    public var intensity: Double?

    private enum CodingKeys: String, CodingKey {
        case profile, intensity
    }

    public init(profile: HapticProfile, intensity: Double? = 0.85) {
        self.profile = profile
        self.intensity = intensity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.profile = (try? container.decodeIfPresent(HapticProfile.self, forKey: .profile)) ?? .mechanicalClick
        if let rawIntensity = try? container.decodeIfPresent(Double.self, forKey: .intensity) {
            self.intensity = min(max(rawIntensity, 0.0), 1.0)
        } else {
            self.intensity = 0.85
        }
    }
}

public enum HapticProfile: String, Codable, Sendable, Equatable, CaseIterable {
    case mechanicalClick = "mechanical_click"
    case softTap = "soft_tap"
    case heavyDetent = "heavy_detent"
    case fineDetent = "fine_detent"
    case rubberFader = "rubber_fader"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = HapticProfile(rawValue: raw) ?? .mechanicalClick
    }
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

    private enum CodingKeys: String, CodingKey {
        case detentsPerRevolution, hasCenterButton, continuous, orientation, min, max, stepCount, centerDetent, stateSource, holdable
    }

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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rawDetents = try? container.decodeIfPresent(Int.self, forKey: .detentsPerRevolution) {
            self.detentsPerRevolution = Swift.max(6, rawDetents)
        } else {
            self.detentsPerRevolution = nil
        }
        self.hasCenterButton = try? container.decodeIfPresent(Bool.self, forKey: .hasCenterButton)
        self.continuous = try? container.decodeIfPresent(Bool.self, forKey: .continuous)
        self.orientation = try? container.decodeIfPresent(SliderOrientation.self, forKey: .orientation)
        self.min = try? container.decodeIfPresent(Double.self, forKey: .min)
        self.max = try? container.decodeIfPresent(Double.self, forKey: .max)
        if let rawStepCount = try? container.decodeIfPresent(Int.self, forKey: .stepCount) {
            self.stepCount = Swift.max(2, rawStepCount)
        } else {
            self.stepCount = nil
        }
        self.centerDetent = try? container.decodeIfPresent(Bool.self, forKey: .centerDetent)
        self.stateSource = try? container.decodeIfPresent(String.self, forKey: .stateSource)
        self.holdable = try? container.decodeIfPresent(Bool.self, forKey: .holdable)
    }
}

public enum SliderOrientation: String, Codable, Sendable, Equatable {
    case vertical
    case horizontal

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = SliderOrientation(rawValue: raw) ?? .vertical
    }
}

public struct DeckAction: Codable, Sendable, Equatable {
    public var type: ActionType
    public var rawType: String?
    public var key: String?
    public var modifiers: [KeyModifier]?
    public var mediaKey: MediaKeyType?
    public var volumeMode: VolumeMode?
    public var volumeStep: Double?
    public var bundleId: String?
    public var profileId: String?
    public var command: String?
    public var watcherCommand: WatcherCommand?
    public var playbackRate: Double?

    private enum CodingKeys: String, CodingKey {
        case type, key, modifiers, mediaKey, volumeMode, volumeStep, bundleId, profileId, command, watcherCommand, playbackRate
    }

    public init(
        type: ActionType,
        key: String? = nil,
        modifiers: [KeyModifier]? = nil,
        mediaKey: MediaKeyType? = nil,
        volumeMode: VolumeMode? = nil,
        volumeStep: Double? = nil,
        bundleId: String? = nil,
        profileId: String? = nil,
        command: String? = nil,
        watcherCommand: WatcherCommand? = nil,
        playbackRate: Double? = nil,
        rawType: String? = nil
    ) {
        self.type = type
        self.rawType = rawType
        self.key = key
        self.modifiers = modifiers
        self.mediaKey = mediaKey
        self.volumeMode = volumeMode
        self.volumeStep = volumeStep
        self.bundleId = bundleId
        self.profileId = profileId
        self.command = command
        self.watcherCommand = watcherCommand
        self.playbackRate = playbackRate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTypeStr = try? container.decodeIfPresent(String.self, forKey: .type)
        if let rawTypeStr, let known = ActionType(rawValue: rawTypeStr), known != .unknown {
            self.type = known
            self.rawType = nil
        } else {
            self.type = .unknown
            self.rawType = (rawTypeStr == ActionType.unknown.rawValue) ? nil : rawTypeStr
        }

        self.key = try? container.decodeIfPresent(String.self, forKey: .key)

        if let rawMods = decodeLossyStringArrayIfPresent(from: container, forKey: .modifiers) {
            self.modifiers = rawMods.compactMap { KeyModifier(rawValue: $0) }
        } else {
            self.modifiers = nil
        }

        if let rawMediaKey = try? container.decodeIfPresent(String.self, forKey: .mediaKey) {
            self.mediaKey = MediaKeyType(rawValue: rawMediaKey)
        } else {
            self.mediaKey = nil
        }

        if let rawVolumeMode = try? container.decodeIfPresent(String.self, forKey: .volumeMode) {
            self.volumeMode = VolumeMode(rawValue: rawVolumeMode)
        } else {
            self.volumeMode = nil
        }

        self.volumeStep = try? container.decodeIfPresent(Double.self, forKey: .volumeStep)
        self.bundleId = try? container.decodeIfPresent(String.self, forKey: .bundleId)
        self.profileId = try? container.decodeIfPresent(String.self, forKey: .profileId)
        self.command = try? container.decodeIfPresent(String.self, forKey: .command)

        if let rawWatcherCmd = try? container.decodeIfPresent(String.self, forKey: .watcherCommand) {
            self.watcherCommand = WatcherCommand(rawValue: rawWatcherCmd)
        } else {
            self.watcherCommand = nil
        }

        if let rawRate = try? container.decodeIfPresent(Double.self, forKey: .playbackRate) {
            self.playbackRate = min(max(rawRate, 0.25), 16.0)
        } else {
            self.playbackRate = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let encodedType = (type == .unknown) ? (rawType ?? ActionType.unknown.rawValue) : type.rawValue
        try container.encode(encodedType, forKey: .type)
        try container.encodeIfPresent(key, forKey: .key)
        try container.encodeIfPresent(modifiers, forKey: .modifiers)
        try container.encodeIfPresent(mediaKey, forKey: .mediaKey)
        try container.encodeIfPresent(volumeMode, forKey: .volumeMode)
        try container.encodeIfPresent(volumeStep, forKey: .volumeStep)
        try container.encodeIfPresent(bundleId, forKey: .bundleId)
        try container.encodeIfPresent(profileId, forKey: .profileId)
        try container.encodeIfPresent(command, forKey: .command)
        try container.encodeIfPresent(watcherCommand, forKey: .watcherCommand)
        try container.encodeIfPresent(playbackRate, forKey: .playbackRate)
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
    case watcherControl
    case unknown

    public static var editableCases: [ActionType] {
        [.hotkey, .modifierHold, .mediaKey, .systemVolume, .launchApp, .switchProfile, .shellCommand, .watcherControl]
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ActionType(rawValue: raw) ?? .unknown
    }
}

public enum WatcherCommand: String, Codable, Sendable, Equatable, CaseIterable {
    case togglePause
    case emergencyStop
    case resume
    case skipIntro
    case nextEpisode
    case speedStep
    case speedSet
    case speedReset
    case toggleMute
    case toggleFullscreen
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

// MARK: - Wire Protocol Messages (v1+)

public struct ActiveAppInfo: Codable, Sendable, Equatable {
    public var bundleId: String
    public var name: String
    public var windowTitle: String?

    private enum CodingKeys: String, CodingKey {
        case bundleId, name, windowTitle
    }

    public init(bundleId: String, name: String, windowTitle: String? = nil) {
        self.bundleId = bundleId
        self.name = name
        self.windowTitle = windowTitle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleId = try container.decode(String.self, forKey: .bundleId)
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.windowTitle = try? container.decodeIfPresent(String.self, forKey: .windowTitle)
    }
}

public struct WidgetState: Codable, Sendable, Equatable {
    public var active: Bool?
    public var value: Double?
    public var muted: Bool?
    public var label: String?
    public var sublabel: String?

    private enum CodingKeys: String, CodingKey {
        case active, value, muted, label, sublabel
    }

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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.active = try? container.decodeIfPresent(Bool.self, forKey: .active)
        self.value = try? container.decodeIfPresent(Double.self, forKey: .value)
        self.muted = try? container.decodeIfPresent(Bool.self, forKey: .muted)
        self.label = try? container.decodeIfPresent(String.self, forKey: .label)
        self.sublabel = try? container.decodeIfPresent(String.self, forKey: .sublabel)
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
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ControlEventKind(rawValue: raw) ?? .unknown
    }
}

public enum ProfileActivateReason: String, Codable, Sendable, Equatable {
    case initialSync = "initial_sync"
    case contextSwitch = "context_switch"
    case manualSelect = "manual_select"
    case profileEdited = "profile_edited"
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ProfileActivateReason(rawValue: raw) ?? .unknown
    }
}

public enum AuthErrorCode: String, Codable, Sendable, Equatable {
    case invalidCode = "invalid_code"
    case expiredCode = "expired_code"
    case invalidToken = "invalid_token"
    case unauthenticated
    case protocolError = "protocol_error"
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = AuthErrorCode(rawValue: raw) ?? .unknown
    }
}

public enum ClientPlatform: String, Codable, Sendable, Equatable {
    case ios
    case android
    case other

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ClientPlatform(rawValue: raw) ?? .other
    }
}

public struct AuthPairMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.pair"
    public var clientId: String
    public var deviceName: String
    public var platform: ClientPlatform
    public var pairingCode: String
    public var protocolVersion: Int?
    public var minProtocolVersion: Int?
    public var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case v, type, clientId, deviceName, platform, pairingCode, protocolVersion, minProtocolVersion, capabilities
    }

    public init(
        v: Int = 1,
        clientId: String,
        deviceName: String,
        platform: ClientPlatform,
        pairingCode: String,
        protocolVersion: Int? = nil,
        minProtocolVersion: Int? = nil,
        capabilities: [String]? = nil
    ) {
        self.v = v
        self.clientId = clientId
        self.deviceName = deviceName
        self.platform = platform
        self.pairingCode = pairingCode
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "auth.pair"
        self.clientId = try container.decode(String.self, forKey: .clientId)
        self.deviceName = try container.decode(String.self, forKey: .deviceName)
        self.platform = (try? container.decodeIfPresent(ClientPlatform.self, forKey: .platform)) ?? .other
        self.pairingCode = try container.decode(String.self, forKey: .pairingCode)
        self.protocolVersion = try? container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        self.minProtocolVersion = try? container.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.capabilities = decodeLossyStringArrayIfPresent(from: container, forKey: .capabilities)
    }
}

public struct AuthPairedMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.paired"
    public var hostId: String
    public var hostName: String
    public var deviceToken: String
    public var protocolVersion: Int?
    public var minProtocolVersion: Int?
    public var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case v, type, hostId, hostName, deviceToken, protocolVersion, minProtocolVersion, capabilities
    }

    public init(
        v: Int = 1,
        hostId: String,
        hostName: String,
        deviceToken: String,
        protocolVersion: Int? = nil,
        minProtocolVersion: Int? = nil,
        capabilities: [String]? = nil
    ) {
        self.v = v
        self.hostId = hostId
        self.hostName = hostName
        self.deviceToken = deviceToken
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "auth.paired"
        self.hostId = try container.decode(String.self, forKey: .hostId)
        self.hostName = (try? container.decodeIfPresent(String.self, forKey: .hostName)) ?? ""
        self.deviceToken = try container.decode(String.self, forKey: .deviceToken)
        self.protocolVersion = try? container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        self.minProtocolVersion = try? container.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.capabilities = decodeLossyStringArrayIfPresent(from: container, forKey: .capabilities)
    }
}

public struct AuthHelloMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.hello"
    public var clientId: String
    public var deviceName: String
    public var platform: ClientPlatform
    public var deviceToken: String
    public var protocolVersion: Int?
    public var minProtocolVersion: Int?
    public var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case v, type, clientId, deviceName, platform, deviceToken, protocolVersion, minProtocolVersion, capabilities
    }

    public init(
        v: Int = 1,
        clientId: String,
        deviceName: String,
        platform: ClientPlatform,
        deviceToken: String,
        protocolVersion: Int? = nil,
        minProtocolVersion: Int? = nil,
        capabilities: [String]? = nil
    ) {
        self.v = v
        self.clientId = clientId
        self.deviceName = deviceName
        self.platform = platform
        self.deviceToken = deviceToken
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "auth.hello"
        self.clientId = try container.decode(String.self, forKey: .clientId)
        self.deviceName = try container.decode(String.self, forKey: .deviceName)
        self.platform = (try? container.decodeIfPresent(ClientPlatform.self, forKey: .platform)) ?? .other
        self.deviceToken = try container.decode(String.self, forKey: .deviceToken)
        self.protocolVersion = try? container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        self.minProtocolVersion = try? container.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.capabilities = decodeLossyStringArrayIfPresent(from: container, forKey: .capabilities)
    }
}

public struct AuthOkMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.ok"
    public var hostId: String
    public var hostName: String
    public var protocolVersion: Int?
    public var minProtocolVersion: Int?
    public var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case v, type, hostId, hostName, protocolVersion, minProtocolVersion, capabilities
    }

    public init(
        v: Int = 1,
        hostId: String,
        hostName: String,
        protocolVersion: Int? = nil,
        minProtocolVersion: Int? = nil,
        capabilities: [String]? = nil
    ) {
        self.v = v
        self.hostId = hostId
        self.hostName = hostName
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "auth.ok"
        self.hostId = try container.decode(String.self, forKey: .hostId)
        self.hostName = (try? container.decodeIfPresent(String.self, forKey: .hostName)) ?? ""
        self.protocolVersion = try? container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        self.minProtocolVersion = try? container.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.capabilities = decodeLossyStringArrayIfPresent(from: container, forKey: .capabilities)
    }
}

public struct AuthErrorMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "auth.error"
    public var code: AuthErrorCode
    public var rawCode: String?
    public var message: String

    private enum CodingKeys: String, CodingKey {
        case v, type, code, message
    }

    public init(v: Int = 1, code: AuthErrorCode, message: String, rawCode: String? = nil) {
        self.v = v
        self.code = code
        self.rawCode = rawCode
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "auth.error"
        let rawCodeStr = try? container.decodeIfPresent(String.self, forKey: .code)
        if let rawCodeStr, let known = AuthErrorCode(rawValue: rawCodeStr), known != .unknown {
            self.code = known
            self.rawCode = nil
        } else {
            self.code = .unknown
            self.rawCode = (rawCodeStr == AuthErrorCode.unknown.rawValue) ? nil : rawCodeStr
        }
        self.message = (try? container.decodeIfPresent(String.self, forKey: .message)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(v, forKey: .v)
        try container.encode(type, forKey: .type)
        let encodedCode = (code == .unknown) ? (rawCode ?? AuthErrorCode.unknown.rawValue) : code.rawValue
        try container.encode(encodedCode, forKey: .code)
        try container.encode(message, forKey: .message)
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

    private enum CodingKeys: String, CodingKey {
        case v, type, reason, activeApp, availableProfiles, profile, initialState
    }

    public init(
        v: Int = 1,
        reason: ProfileActivateReason,
        activeApp: ActiveAppInfo? = nil,
        availableProfiles: [ProfileSummary]? = nil,
        profile: DeckProfile,
        initialState: [String: WidgetState]? = nil
    ) {
        self.v = v
        self.reason = reason
        self.activeApp = activeApp
        self.availableProfiles = availableProfiles
        self.profile = profile.clientSanitized()
        self.initialState = initialState
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "profile.activate"
        self.reason = (try? container.decodeIfPresent(ProfileActivateReason.self, forKey: .reason)) ?? .unknown
        self.activeApp = try? container.decodeIfPresent(ActiveAppInfo.self, forKey: .activeApp)
        if let summaries = decodeLossyArrayIfPresent(ProfileSummary.self, from: container, forKey: .availableProfiles) {
            self.availableProfiles = summaries.filter { !$0.id.isEmpty }
        } else {
            self.availableProfiles = nil
        }
        self.profile = try container.decode(DeckProfile.self, forKey: .profile)
        self.initialState = decodeLossyDictionaryIfPresent(WidgetState.self, from: container, forKey: .initialState)
    }
}

public struct ProfileSelectMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "profile.select"
    public var profileId: String
    public var pin: Bool?

    private enum CodingKeys: String, CodingKey {
        case v, type, profileId, pin
    }

    public init(v: Int = 1, profileId: String, pin: Bool? = false) {
        self.v = v
        self.profileId = profileId
        self.pin = pin
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "profile.select"
        self.profileId = try container.decode(String.self, forKey: .profileId)
        self.pin = try? container.decodeIfPresent(Bool.self, forKey: .pin)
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

    private enum CodingKeys: String, CodingKey {
        case v, type, widgetId, event, delta, value, velocity, ts
    }

    public init(
        v: Int = 1,
        widgetId: String,
        event: ControlEventKind,
        delta: Int? = nil,
        value: Double? = nil,
        velocity: Double? = nil,
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.v = v
        self.widgetId = widgetId
        self.event = event
        self.delta = delta
        self.value = value
        self.velocity = velocity
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "control.event"
        self.widgetId = try container.decode(String.self, forKey: .widgetId)
        self.event = (try? container.decodeIfPresent(ControlEventKind.self, forKey: .event)) ?? .unknown
        self.delta = try? container.decodeIfPresent(Int.self, forKey: .delta)
        self.value = try? container.decodeIfPresent(Double.self, forKey: .value)
        self.velocity = try? container.decodeIfPresent(Double.self, forKey: .velocity)
        self.ts = (try? container.decodeIfPresent(Int64.self, forKey: .ts)) ?? Int64(Date().timeIntervalSince1970 * 1000)
    }
}

public struct StatePatchMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "state.patch"
    public var updates: [String: WidgetState]

    private enum CodingKeys: String, CodingKey {
        case v, type, updates
    }

    public init(v: Int = 1, updates: [String: WidgetState]) {
        self.v = v
        self.updates = updates
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "state.patch"
        self.updates = decodeLossyDictionaryIfPresent(WidgetState.self, from: container, forKey: .updates) ?? [:]
    }
}

public struct HapticPreviewMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String = "haptic.preview"
    public var profile: HapticProfile
    public var intensity: Double?

    private enum CodingKeys: String, CodingKey {
        case v, type, profile, intensity
    }

    public init(v: Int = 1, profile: HapticProfile, intensity: Double? = 0.9) {
        self.v = v
        self.profile = profile
        self.intensity = intensity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "haptic.preview"
        self.profile = (try? container.decodeIfPresent(HapticProfile.self, forKey: .profile)) ?? .mechanicalClick
        if let rawIntensity = try? container.decodeIfPresent(Double.self, forKey: .intensity) {
            self.intensity = min(max(rawIntensity, 0.0), 1.0)
        } else {
            self.intensity = 0.9
        }
    }
}

public struct HeartbeatMessage: Codable, Sendable, Equatable {
    public var v: Int = 1
    public var type: String
    public var ts: Int64

    private enum CodingKeys: String, CodingKey {
        case v, type, ts
    }

    public init(v: Int = 1, type: String, ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.v = v
        self.type = type
        self.ts = ts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.v = (try? container.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        self.type = try container.decode(String.self, forKey: .type)
        self.ts = (try? container.decodeIfPresent(Int64.self, forKey: .ts)) ?? 0
    }
}

public enum InboundClientMessage: Sendable, Equatable {
    case authPair(AuthPairMessage)
    case authHello(AuthHelloMessage)
    case controlEvent(ControlEventMessage)
    case profileSelect(ProfileSelectMessage)
    case ping(HeartbeatMessage)
    case pong(HeartbeatMessage)
    case unknown(type: String)

    private struct Envelope: Decodable {
        let v: Int
        let type: String
    }

    public static func decode(from data: Data) throws -> InboundClientMessage {
        let decoder = JSONDecoder()
        let env = try decoder.decode(Envelope.self, from: data)
        guard env.v >= 1 else {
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
            return .unknown(type: env.type)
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
