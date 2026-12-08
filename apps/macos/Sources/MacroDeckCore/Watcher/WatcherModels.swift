import CoreGraphics
import Foundation

public enum WatcherMode: String, Codable, Sendable, Equatable, CaseIterable {
    case active
    case paused
    case emergencyStopped

    public var displayBadge: String {
        switch self {
        case .active: return "ACTIVE"
        case .paused: return "PAUSED"
        case .emergencyStopped: return "STOPPED"
        }
    }
}

public enum WatcherTier: String, Codable, Sendable, Equatable, CaseIterable {
    case tier1DOM = "tier1_dom"
    case tier2AX = "tier2_ax"
    case tier2OCR = "tier2_ocr"
    case shortcut = "shortcut"
    case audioFallback = "audio_fallback"
}

public enum WatcherROI: String, Codable, Sendable, Equatable, CaseIterable {
    case bottomRightSkip
    case centerModal
    case fullFrame

    /// Normalized top-left coordinate rectangle within the captured window image (`0.0...1.0`).
    public var normalizedTopLeftRect: CGRect {
        switch self {
        case .bottomRightSkip:
            return CGRect(x: 0.50, y: 0.55, width: 0.50, height: 0.45)
        case .centerModal:
            return CGRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        case .fullFrame:
            return CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
        }
    }
}

public struct WatcherConfiguration: Codable, Sendable, Equatable {
    public static let defaultChromiumBundleIds: [String] = [
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
    ]

    public static let defaultWhitelistedTargetBundleIds: [String] = [
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.videolan.vlc",
        "com.colliderli.iina",
        "com.apple.Safari",
    ]

    public static let defaultSpeedSteps: [Double] = [1.0, 2.0, 4.0, 8.0, 16.0]

    public var chromiumBundleIds: [String]
    public var whitelistedTargetBundleIds: [String]
    public var autoSkipAds: Bool
    public var autoDismissOverlays: Bool
    public var autoSkipIntro: Bool
    public var ocrConfidenceThreshold: Double
    public var postClickCooldownSeconds: TimeInterval
    public var signatureDedupeWindowSeconds: TimeInterval
    public var frameDiffThreshold: Double
    public var scanIntervalSeconds: TimeInterval
    public var speedSteps: [Double]
    public var skipIntroSeconds: Double
    public var preferFastOCR: Bool

    public init(
        chromiumBundleIds: [String] = WatcherConfiguration.defaultChromiumBundleIds,
        whitelistedTargetBundleIds: [String] = WatcherConfiguration.defaultWhitelistedTargetBundleIds,
        autoSkipAds: Bool = true,
        autoDismissOverlays: Bool = true,
        autoSkipIntro: Bool = true,
        ocrConfidenceThreshold: Double = 0.65,
        postClickCooldownSeconds: TimeInterval = 0.75,
        signatureDedupeWindowSeconds: TimeInterval = 2.0,
        frameDiffThreshold: Double = 0.015,
        scanIntervalSeconds: TimeInterval = 1.0,
        speedSteps: [Double] = WatcherConfiguration.defaultSpeedSteps,
        skipIntroSeconds: Double = 85.0,
        preferFastOCR: Bool = false
    ) {
        self.chromiumBundleIds = chromiumBundleIds
        self.whitelistedTargetBundleIds = whitelistedTargetBundleIds
        self.autoSkipAds = autoSkipAds
        self.autoDismissOverlays = autoDismissOverlays
        self.autoSkipIntro = autoSkipIntro
        self.ocrConfidenceThreshold = min(max(ocrConfidenceThreshold, 0.1), 1.0)
        self.postClickCooldownSeconds = min(max(postClickCooldownSeconds, 0.5), 2.0)
        self.signatureDedupeWindowSeconds = max(signatureDedupeWindowSeconds, 0.5)
        self.frameDiffThreshold = min(max(frameDiffThreshold, 0.0), 1.0)
        self.scanIntervalSeconds = max(scanIntervalSeconds, 0.25)
        self.speedSteps = speedSteps.isEmpty ? WatcherConfiguration.defaultSpeedSteps : speedSteps
        self.skipIntroSeconds = max(skipIntroSeconds, 1.0)
        self.preferFastOCR = preferFastOCR
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let chromium = try container.decodeIfPresent([String].self, forKey: .chromiumBundleIds)
            ?? WatcherConfiguration.defaultChromiumBundleIds
        let whitelist = try container.decodeIfPresent([String].self, forKey: .whitelistedTargetBundleIds)
            ?? WatcherConfiguration.defaultWhitelistedTargetBundleIds
        let autoSkipAds = try container.decodeIfPresent(Bool.self, forKey: .autoSkipAds) ?? true
        let autoDismissOverlays = try container.decodeIfPresent(Bool.self, forKey: .autoDismissOverlays) ?? true
        let autoSkipIntro = try container.decodeIfPresent(Bool.self, forKey: .autoSkipIntro) ?? true
        let ocrThreshold = try container.decodeIfPresent(Double.self, forKey: .ocrConfidenceThreshold) ?? 0.65
        let cooldown = try container.decodeIfPresent(TimeInterval.self, forKey: .postClickCooldownSeconds) ?? 0.75
        let dedupe = try container.decodeIfPresent(TimeInterval.self, forKey: .signatureDedupeWindowSeconds) ?? 2.0
        let frameDiff = try container.decodeIfPresent(Double.self, forKey: .frameDiffThreshold) ?? 0.015
        let scanInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .scanIntervalSeconds) ?? 1.0
        let steps = try container.decodeIfPresent([Double].self, forKey: .speedSteps)
            ?? WatcherConfiguration.defaultSpeedSteps
        let skipSeconds = try container.decodeIfPresent(Double.self, forKey: .skipIntroSeconds) ?? 85.0
        let fastOCR = try container.decodeIfPresent(Bool.self, forKey: .preferFastOCR) ?? false

        self.init(
            chromiumBundleIds: chromium,
            whitelistedTargetBundleIds: whitelist,
            autoSkipAds: autoSkipAds,
            autoDismissOverlays: autoDismissOverlays,
            autoSkipIntro: autoSkipIntro,
            ocrConfidenceThreshold: ocrThreshold,
            postClickCooldownSeconds: cooldown,
            signatureDedupeWindowSeconds: dedupe,
            frameDiffThreshold: frameDiff,
            scanIntervalSeconds: scanInterval,
            speedSteps: steps,
            skipIntroSeconds: skipSeconds,
            preferFastOCR: fastOCR
        )
    }

    public func isChromium(bundleId: String) -> Bool {
        chromiumBundleIds.contains(bundleId)
    }

    public func isWhitelisted(bundleId: String) -> Bool {
        whitelistedTargetBundleIds.contains(bundleId)
    }
}

public struct WatcherTargetInfo: Codable, Sendable, Equatable {
    public var bundleId: String
    public var appName: String
    public var pid: Int32
    public var windowTitle: String?
    public var isChromium: Bool
    public var isWhitelisted: Bool

    public var displayName: String {
        appName.isEmpty ? bundleId : appName
    }

    public init(
        bundleId: String,
        appName: String,
        pid: Int32,
        windowTitle: String? = nil,
        isChromium: Bool,
        isWhitelisted: Bool
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.isChromium = isChromium
        self.isWhitelisted = isWhitelisted
    }
}

public enum WatcherActionKind: String, Codable, Sendable, Equatable, CaseIterable {
    case adFastForward
    case adSeekFallback
    case skipAdClick
    case skipIntroClick
    case skipIntroSeek
    case overlayDismissed
    case nextEpisode
    case speedChanged
    case muteToggled
    case fullscreenToggled
    case blockedNonWhitelisted
    case unsupportedControl
    case emergencyStopped
}

public struct WatcherActionRecord: Codable, Sendable, Equatable {
    public var kind: WatcherActionKind
    public var summary: String
    public var shortLabel: String
    public var tier: WatcherTier
    public var targetBundleId: String?
    public var timestamp: Date

    public init(
        kind: WatcherActionKind,
        summary: String,
        shortLabel: String,
        tier: WatcherTier,
        targetBundleId: String? = nil,
        timestamp: Date = Date()
    ) {
        self.kind = kind
        self.summary = summary
        self.shortLabel = shortLabel
        self.tier = tier
        self.targetBundleId = targetBundleId
        self.timestamp = timestamp
    }
}

public enum ChromiumBridgeStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case idle
    case ready
    case automationDenied
    case jsFromAppleEventsDisabled
    case noActiveTab
    case scriptError
}

public enum ScreenWatcherStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case idle
    case ready
    case accessibilityDenied
    case screenRecordingDenied
    case captureFailed
}

public struct WatcherStatusSnapshot: Sendable, Equatable {
    public var mode: WatcherMode
    public var activeTarget: WatcherTargetInfo?
    public var lastAction: WatcherActionRecord?
    public var playbackSpeed: Double
    public var isMuted: Bool
    public var chromiumStatus: ChromiumBridgeStatus
    public var screenStatus: ScreenWatcherStatus
    public var updatedAt: Date

    public init(
        mode: WatcherMode = .paused,
        activeTarget: WatcherTargetInfo? = nil,
        lastAction: WatcherActionRecord? = nil,
        playbackSpeed: Double = 1.0,
        isMuted: Bool = false,
        chromiumStatus: ChromiumBridgeStatus = .idle,
        screenStatus: ScreenWatcherStatus = .idle,
        updatedAt: Date = Date()
    ) {
        self.mode = mode
        self.activeTarget = activeTarget
        self.lastAction = lastAction
        self.playbackSpeed = playbackSpeed
        self.isMuted = isMuted
        self.chromiumStatus = chromiumStatus
        self.screenStatus = screenStatus
        self.updatedAt = updatedAt
    }

    public var formattedSpeed: String {
        if playbackSpeed.rounded() == playbackSpeed {
            return String(Int(playbackSpeed))
        }
        return String(format: "%.2g", playbackSpeed)
    }

    public func widgetState(for stateSource: String) -> WidgetState? {
        switch stateSource {
        case "watcher.status":
            return WidgetState(
                active: mode == .active,
                label: mode.displayBadge,
                sublabel: activeTarget?.displayName ?? "NO TARGET"
            )
        case "watcher.emergencyStop":
            return WidgetState(
                active: mode == .emergencyStopped,
                label: mode == .emergencyStopped ? "STOPPED" : "KILL SW",
                sublabel: mode == .emergencyStopped ? "TAP RESUME" : "EMERGENCY"
            )
        case "watcher.lastAction":
            return WidgetState(
                active: lastAction != nil && mode == .active,
                label: "SKIP +85S",
                sublabel: lastAction?.shortLabel ?? "READY"
            )
        case "watcher.speed":
            return WidgetState(
                active: playbackSpeed > 1.0,
                value: playbackSpeed,
                label: "\(formattedSpeed)X",
                sublabel: playbackSpeed > 1.0 ? "TAP STEP" : "NORMAL"
            )
        case "watcher.mute":
            return WidgetState(
                active: isMuted,
                muted: isMuted,
                label: "MUTE",
                sublabel: isMuted ? "MUTED" : "AUDIO"
            )
        default:
            return nil
        }
    }

    public func widgetStates(for profile: DeckProfile) -> [String: WidgetState] {
        var states: [String: WidgetState] = [:]
        for widget in profile.widgets {
            if let source = widget.config?.stateSource,
               let state = widgetState(for: source) {
                states[widget.id] = state
            }
        }
        return states
    }
}

public struct ChromiumDOMScanResult: Codable, Sendable, Equatable {
    public var foundVideo: Bool
    public var adShowing: Bool
    public var adAction: String?
    public var playbackRateClamped: Bool
    public var playbackRate: Double?
    public var currentTime: Double?
    public var duration: Double?
    public var muted: Bool?
    public var fullscreen: Bool?
    public var clickedSkip: Bool
    public var clickSignature: String?
    public var clickedLabel: String?
    public var clickedNextEpisode: Bool
    public var dismissedOverlayCount: Int
    public var observerInstalled: Bool
    public var url: String?
    public var title: String?

    private enum CodingKeys: String, CodingKey {
        case foundVideo
        case adShowing
        case adAction
        case playbackRateClamped
        case playbackRate
        case currentTime
        case duration
        case muted
        case fullscreen
        case clickedSkip
        case clickSignature
        case clickedLabel
        case clickedNextEpisode
        case dismissedOverlayCount
        case observerInstalled
        case url
        case title
    }

    public init(
        foundVideo: Bool = false,
        adShowing: Bool = false,
        adAction: String? = nil,
        playbackRateClamped: Bool = false,
        playbackRate: Double? = nil,
        currentTime: Double? = nil,
        duration: Double? = nil,
        muted: Bool? = nil,
        fullscreen: Bool? = nil,
        clickedSkip: Bool = false,
        clickSignature: String? = nil,
        clickedLabel: String? = nil,
        clickedNextEpisode: Bool = false,
        dismissedOverlayCount: Int = 0,
        observerInstalled: Bool = false,
        url: String? = nil,
        title: String? = nil
    ) {
        self.foundVideo = foundVideo
        self.adShowing = adShowing
        self.adAction = adAction
        self.playbackRateClamped = playbackRateClamped
        self.playbackRate = playbackRate
        self.currentTime = currentTime
        self.duration = duration
        self.muted = muted
        self.fullscreen = fullscreen
        self.clickedSkip = clickedSkip
        self.clickSignature = clickSignature
        self.clickedLabel = clickedLabel
        self.clickedNextEpisode = clickedNextEpisode
        self.dismissedOverlayCount = dismissedOverlayCount
        self.observerInstalled = observerInstalled
        self.url = url
        self.title = title
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.foundVideo = (try? container.decodeIfPresent(Bool.self, forKey: .foundVideo)) ?? false
        self.adShowing = (try? container.decodeIfPresent(Bool.self, forKey: .adShowing)) ?? false
        self.adAction = try? container.decodeIfPresent(String.self, forKey: .adAction)
        self.playbackRateClamped = (try? container.decodeIfPresent(Bool.self, forKey: .playbackRateClamped)) ?? false
        self.playbackRate = try? container.decodeIfPresent(Double.self, forKey: .playbackRate)
        self.currentTime = try? container.decodeIfPresent(Double.self, forKey: .currentTime)
        self.duration = try? container.decodeIfPresent(Double.self, forKey: .duration)
        self.muted = try? container.decodeIfPresent(Bool.self, forKey: .muted)
        self.fullscreen = try? container.decodeIfPresent(Bool.self, forKey: .fullscreen)
        self.clickedSkip = (try? container.decodeIfPresent(Bool.self, forKey: .clickedSkip)) ?? false
        self.clickSignature = try? container.decodeIfPresent(String.self, forKey: .clickSignature)
        self.clickedLabel = try? container.decodeIfPresent(String.self, forKey: .clickedLabel)
        self.clickedNextEpisode = (try? container.decodeIfPresent(Bool.self, forKey: .clickedNextEpisode)) ?? false
        self.dismissedOverlayCount = (try? container.decodeIfPresent(Int.self, forKey: .dismissedOverlayCount)) ?? 0
        self.observerInstalled = (try? container.decodeIfPresent(Bool.self, forKey: .observerInstalled)) ?? false
        self.url = try? container.decodeIfPresent(String.self, forKey: .url)
        self.title = try? container.decodeIfPresent(String.self, forKey: .title)
    }
}
