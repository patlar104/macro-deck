import ApplicationServices
import CoreGraphics
import Foundation

public struct AXNodeSnapshot: Sendable, Equatable {
    public var id: String
    public var role: String
    public var subrole: String?
    public var title: String?
    public var label: String?
    public var frame: CGRect?
    public var actions: [String]
    public var isEnabled: Bool

    public init(
        id: String,
        role: String,
        title: String? = nil,
        label: String? = nil,
        frame: CGRect? = nil,
        actions: [String] = [],
        isEnabled: Bool = true,
        subrole: String? = nil
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.frame = frame
        self.actions = actions
        self.isEnabled = isEnabled
    }
}

public protocol AXElementProviding: Sendable {
    func isTrusted() -> Bool
    func focusedWindowTree(pid: pid_t, maxDepth: Int, maxNodes: Int) -> [AXNodeSnapshot]
    func performPress(nodeId: String, pid: pid_t) -> Bool
}

public final class SystemAXElementProvider: AXElementProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var cachedElementsByPID: [pid_t: [String: AXUIElement]] = [:]

    public init() {}

    public func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func focusedWindowTree(pid: pid_t, maxDepth: Int = 8, maxNodes: Int = 250) -> [AXNodeSnapshot] {
        guard isTrusted(), pid > 0, maxDepth >= 0, maxNodes > 0 else {
            return []
        }

        let appElement = AXUIElementCreateApplication(pid)
        guard let rootWindow = resolveFocusedWindow(for: appElement) else {
            lock.lock()
            cachedElementsByPID[pid] = [:]
            lock.unlock()
            return []
        }

        var snapshots: [AXNodeSnapshot] = []
        var elementCache: [String: AXUIElement] = [:]
        var queue: [(element: AXUIElement, pathId: String, depth: Int)] = [(rootWindow, "0", 0)]
        var cursor = 0

        while cursor < queue.count && snapshots.count < maxNodes {
            let current = queue[cursor]
            cursor += 1

            let snapshot = makeSnapshot(from: current.element, id: current.pathId)
            snapshots.append(snapshot)
            elementCache[current.pathId] = current.element

            if current.depth < maxDepth {
                let children = copyChildren(of: current.element)
                for (index, child) in children.enumerated() {
                    if snapshots.count + (queue.count - cursor) >= maxNodes {
                        break
                    }
                    queue.append((child, "\(current.pathId).\(index)", current.depth + 1))
                }
            }
        }

        lock.lock()
        cachedElementsByPID[pid] = elementCache
        lock.unlock()

        return snapshots
    }

    public func performPress(nodeId: String, pid: pid_t) -> Bool {
        guard isTrusted(), pid > 0 else { return false }

        lock.lock()
        let element = cachedElementsByPID[pid]?[nodeId]
        lock.unlock()

        guard let target = element else { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    private func resolveFocusedWindow(for appElement: AXUIElement) -> AXUIElement? {
        if let focused = copyElementAttribute(appElement, attribute: kAXFocusedWindowAttribute) {
            return focused
        }
        if let main = copyElementAttribute(appElement, attribute: kAXMainWindowAttribute) {
            return main
        }
        var windowsValue: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue)
        if err == .success, let windows = windowsValue as? [AXUIElement], let first = windows.first {
            return first
        }
        return nil
    }

    private func copyElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let cfValue = value else { return nil }
        guard CFGetTypeID(cfValue) == AXUIElementGetTypeID() else { return nil }
        return (cfValue as! AXUIElement)
    }

    private func copyStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    private func copyBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        if let boolVal = value as? Bool {
            return boolVal
        }
        if let numVal = value as? NSNumber {
            return numVal.boolValue
        }
        return nil
    }

    private func copyFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let gotPos = AXValueGetValue(posVal as! AXValue, .cgPoint, &point)
        let gotSize = AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        guard gotPos, gotSize else { return nil }
        return CGRect(origin: point, size: size)
    }

    private func copyActions(of element: AXUIElement) -> [String] {
        var namesRef: CFArray?
        let err = AXUIElementCopyActionNames(element, &namesRef)
        guard err == .success, let names = namesRef as? [String] else {
            return []
        }
        return names
    }

    private func copyChildren(of element: AXUIElement) -> [AXUIElement] {
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else {
            return []
        }
        return children
    }

    private func makeSnapshot(from element: AXUIElement, id: String) -> AXNodeSnapshot {
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute) ?? "AXUnknown"
        let subrole = copyStringAttribute(element, attribute: kAXSubroleAttribute)
        let title = copyStringAttribute(element, attribute: kAXTitleAttribute)
        let description = copyStringAttribute(element, attribute: kAXDescriptionAttribute)
        let help = copyStringAttribute(element, attribute: kAXHelpAttribute)
        let label = (description?.isEmpty == false) ? description : help
        let isEnabled = copyBoolAttribute(element, attribute: kAXEnabledAttribute) ?? true
        let frame = copyFrame(of: element)
        let actions = copyActions(of: element)

        return AXNodeSnapshot(
            id: id,
            role: role,
            title: title,
            label: label,
            frame: frame,
            actions: actions,
            isEnabled: isEnabled,
            subrole: subrole
        )
    }
}

public enum AXTargetKind: String, Sendable, Equatable, CaseIterable {
    case skipAd = "skip_ad"
    case skipIntro = "skip_intro"
    case nextEpisode = "next_episode"
    case dismissOverlay = "dismiss_overlay"
    case fullscreen = "fullscreen"

    public var signature: String { rawValue }

    public var actionKind: WatcherActionKind {
        switch self {
        case .skipAd: return .skipAdClick
        case .skipIntro: return .skipIntroClick
        case .nextEpisode: return .nextEpisode
        case .dismissOverlay: return .overlayDismissed
        case .fullscreen: return .fullscreenToggled
        }
    }
}

public struct AXTargetMatch: Sendable, Equatable {
    public var node: AXNodeSnapshot
    public var kind: AXTargetKind
    public var matchedText: String

    public var signature: String { kind.signature }
    public var actionKind: WatcherActionKind { kind.actionKind }

    public init(node: AXNodeSnapshot, kind: AXTargetKind, matchedText: String) {
        self.node = node
        self.kind = kind
        self.matchedText = matchedText
    }
}

public struct AXExecutionResult: Sendable, Equatable {
    public var status: ScreenWatcherStatus
    public var match: AXTargetMatch?
    public var pressed: Bool
    public var blockedNonWhitelisted: Bool
    public var actionRecord: WatcherActionRecord?

    public init(
        status: ScreenWatcherStatus,
        match: AXTargetMatch? = nil,
        pressed: Bool = false,
        blockedNonWhitelisted: Bool = false,
        actionRecord: WatcherActionRecord? = nil
    ) {
        self.status = status
        self.match = match
        self.pressed = pressed
        self.blockedNonWhitelisted = blockedNonWhitelisted
        self.actionRecord = actionRecord
    }
}

public final class AXTargetMatcher: Sendable {
    public static let defaultMaxDepth = 8
    public static let defaultMaxNodes = 250

    private let provider: any AXElementProviding

    public init(provider: any AXElementProviding = SystemAXElementProvider()) {
        self.provider = provider
    }

    public func isTrusted() -> Bool {
        provider.isTrusted()
    }

    public func matchNodes(
        _ nodes: [AXNodeSnapshot],
        allowedKinds: Set<AXTargetKind> = [.skipAd, .skipIntro, .dismissOverlay]
    ) -> [AXTargetMatch] {
        var matches: [AXTargetMatch] = []
        for node in nodes {
            guard isActionableControl(node) else { continue }
            guard let (kind, matchedText) = classify(node: node, allowedKinds: allowedKinds) else {
                continue
            }
            matches.append(AXTargetMatch(node: node, kind: kind, matchedText: matchedText))
        }
        return matches
    }

    public func findMatch(
        for target: WatcherTargetInfo,
        configuration: WatcherConfiguration,
        maxDepth: Int = AXTargetMatcher.defaultMaxDepth,
        maxNodes: Int = AXTargetMatcher.defaultMaxNodes
    ) -> AXTargetMatch? {
        guard provider.isTrusted() else { return nil }
        let allowed = allowedAutoKinds(for: configuration)
        guard !allowed.isEmpty else { return nil }

        let tree = provider.focusedWindowTree(pid: target.pid, maxDepth: maxDepth, maxNodes: maxNodes)
        let matches = matchNodes(tree, allowedKinds: allowed)
        return prioritizedMatch(from: matches)
    }

    public func findNextEpisodeMatch(
        for target: WatcherTargetInfo,
        maxDepth: Int = AXTargetMatcher.defaultMaxDepth,
        maxNodes: Int = AXTargetMatcher.defaultMaxNodes
    ) -> AXTargetMatch? {
        guard provider.isTrusted() else { return nil }
        let tree = provider.focusedWindowTree(pid: target.pid, maxDepth: maxDepth, maxNodes: maxNodes)
        return matchNodes(tree, allowedKinds: [.nextEpisode]).first
    }

    public func findFullscreenMatch(
        for target: WatcherTargetInfo,
        maxDepth: Int = AXTargetMatcher.defaultMaxDepth,
        maxNodes: Int = AXTargetMatcher.defaultMaxNodes
    ) -> AXTargetMatch? {
        guard provider.isTrusted() else { return nil }
        let tree = provider.focusedWindowTree(pid: target.pid, maxDepth: maxDepth, maxNodes: maxNodes)
        return matchNodes(tree, allowedKinds: [.fullscreen]).first
    }

    public func press(_ match: AXTargetMatch, target: WatcherTargetInfo) -> Bool {
        guard target.isWhitelisted, provider.isTrusted() else {
            return false
        }
        return provider.performPress(nodeId: match.node.id, pid: target.pid)
    }

    public func detectAndPress(
        target: WatcherTargetInfo,
        configuration: WatcherConfiguration,
        maxDepth: Int = AXTargetMatcher.defaultMaxDepth,
        maxNodes: Int = AXTargetMatcher.defaultMaxNodes
    ) -> AXExecutionResult {
        guard provider.isTrusted() else {
            return AXExecutionResult(status: .accessibilityDenied)
        }

        let allowed = allowedAutoKinds(for: configuration)
        guard !allowed.isEmpty else {
            return AXExecutionResult(status: .ready)
        }

        let tree = provider.focusedWindowTree(pid: target.pid, maxDepth: maxDepth, maxNodes: maxNodes)
        let matches = matchNodes(tree, allowedKinds: allowed)
        guard let best = prioritizedMatch(from: matches) else {
            return AXExecutionResult(status: .ready)
        }

        guard target.isWhitelisted else {
            let record = WatcherActionRecord(
                kind: .blockedNonWhitelisted,
                summary: "Blocked AX \(best.signature) press on non-whitelisted app \(target.displayName)",
                shortLabel: "BLOCKED",
                tier: .tier2AX,
                targetBundleId: target.bundleId
            )
            return AXExecutionResult(
                status: .ready,
                match: best,
                pressed: false,
                blockedNonWhitelisted: true,
                actionRecord: record
            )
        }

        let pressed = provider.performPress(nodeId: best.node.id, pid: target.pid)
        guard pressed else {
            return AXExecutionResult(status: .ready, match: best, pressed: false)
        }

        let record = WatcherActionRecord(
            kind: best.actionKind,
            summary: "AX pressed \"\(best.matchedText)\" in \(target.displayName)",
            shortLabel: shortLabel(for: best.kind),
            tier: .tier2AX,
            targetBundleId: target.bundleId
        )
        return AXExecutionResult(
            status: .ready,
            match: best,
            pressed: true,
            blockedNonWhitelisted: false,
            actionRecord: record
        )
    }

    private func allowedAutoKinds(for configuration: WatcherConfiguration) -> Set<AXTargetKind> {
        var kinds: Set<AXTargetKind> = []
        if configuration.autoSkipAds {
            kinds.insert(.skipAd)
        }
        if configuration.autoSkipIntro {
            kinds.insert(.skipIntro)
        }
        if configuration.autoDismissOverlays {
            kinds.insert(.dismissOverlay)
        }
        return kinds
    }

    private func prioritizedMatch(from matches: [AXTargetMatch]) -> AXTargetMatch? {
        let priority: [AXTargetKind] = [.skipAd, .skipIntro, .dismissOverlay, .nextEpisode, .fullscreen]
        for kind in priority {
            if let match = matches.first(where: { $0.kind == kind }) {
                return match
            }
        }
        return matches.first
    }

    private func isActionableControl(_ node: AXNodeSnapshot) -> Bool {
        guard node.isEnabled else { return false }
        let nonControlRoles: Set<String> = [
            "AXWindow",
            "AXApplication",
            "AXScrollArea",
            "AXWebArea",
            "AXStaticText",
            "AXImage",
        ]
        guard !nonControlRoles.contains(node.role) else { return false }
        return node.actions.contains("AXPress") || node.actions.contains("AXConfirm")
    }

    private static let windowChromeSubroles: Set<String> = [
        "AXCloseButton",
        "AXMinimizeButton",
        "AXZoomButton",
        "AXFullScreenButton",
    ]

    private func isWindowChrome(_ node: AXNodeSnapshot) -> Bool {
        guard let subrole = node.subrole else { return false }
        return Self.windowChromeSubroles.contains(subrole)
    }

    private func classify(
        node: AXNodeSnapshot,
        allowedKinds: Set<AXTargetKind>
    ) -> (AXTargetKind, String)? {
        let isChrome = isWindowChrome(node)
        let candidates = [node.title, node.label].compactMap { $0 }
        for raw in candidates {
            let normalized = Self.normalizeText(raw)
            guard !normalized.isEmpty else { continue }

            // Check Skip Intro before Skip Ad so "skip intro" is never misclassified.
            if !isChrome, allowedKinds.contains(.skipIntro), Self.matchesSkipIntro(normalized) {
                return (.skipIntro, raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if !isChrome, allowedKinds.contains(.skipAd), Self.matchesSkipAd(normalized) {
                return (.skipAd, raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if !isChrome, allowedKinds.contains(.nextEpisode), Self.matchesNextEpisode(normalized) {
                return (.nextEpisode, raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if !isChrome, allowedKinds.contains(.dismissOverlay), Self.matchesDismissOverlay(normalized) {
                return (.dismissOverlay, raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if allowedKinds.contains(.fullscreen), Self.matchesFullscreen(normalized) {
                return (.fullscreen, raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return nil
    }

    private func shortLabel(for kind: AXTargetKind) -> String {
        switch kind {
        case .skipAd: return "SKIP AD"
        case .skipIntro: return "SKIP INTRO"
        case .nextEpisode: return "NEXT EP"
        case .dismissOverlay: return "DISMISS"
        case .fullscreen: return "FULLSCRN"
        }
    }

    static func normalizeText(_ text: String) -> String {
        let lowered = text.lowercased()
        let cleaned = lowered.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch.isWhitespace {
                return ch
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func matchesSkipAd(_ normalized: String) -> Bool {
        let phrases = ["skip ad", "skip ads", "skip commercial", "skip sponsorship"]
        if phrases.contains(where: { normalized == $0 || normalized.hasPrefix($0 + " ") }) {
            return true
        }
        return normalized == "skip"
    }

    static func matchesSkipIntro(_ normalized: String) -> Bool {
        let phrases = ["skip intro", "skip opening", "skip recap", "skip credits"]
        return phrases.contains(where: { normalized == $0 || normalized.hasPrefix($0 + " ") })
    }

    static func matchesNextEpisode(_ normalized: String) -> Bool {
        let phrases = ["next episode", "next ep", "watch next", "play next"]
        return phrases.contains(where: { normalized == $0 || normalized.hasPrefix($0 + " ") })
    }

    static func matchesDismissOverlay(_ normalized: String) -> Bool {
        let phrases = [
            "dismiss",
            "close dialog",
            "close modal",
            "close overlay",
            "close popup",
            "no thanks",
            "not now",
            "maybe later",
            "got it",
        ]
        return phrases.contains(where: { normalized == $0 })
    }

    static func matchesFullscreen(_ normalized: String) -> Bool {
        let phrases = [
            "fullscreen",
            "full screen",
            "enter full screen",
            "exit full screen",
            "toggle fullscreen",
            "toggle full screen",
        ]
        return phrases.contains(where: { normalized == $0 || normalized.contains($0) })
    }
}
