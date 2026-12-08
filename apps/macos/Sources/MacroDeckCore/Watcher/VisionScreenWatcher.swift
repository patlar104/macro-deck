import CoreGraphics
import Foundation
import Vision

public struct OCRTextObservation: Sendable, Equatable {
    public var text: String
    public var confidence: Float
    /// Normalized bounding box in Vision's bottom-left coordinate space (`0.0...1.0`)
    /// relative to the image passed to `TextRecognizing`.
    public var normalizedBoundingBox: CGRect

    public init(text: String, confidence: Float, normalizedBoundingBox: CGRect) {
        self.text = text
        self.confidence = confidence
        self.normalizedBoundingBox = normalizedBoundingBox
    }
}

public protocol TextRecognizing: Sendable {
    func recognizeText(in image: CGImage, usesLanguageCorrection: Bool, fastMode: Bool) throws -> [OCRTextObservation]
}

public final class VisionTextRecognizer: TextRecognizing, Sendable {
    public init() {}

    public func recognizeText(
        in image: CGImage,
        usesLanguageCorrection: Bool = false,
        fastMode: Bool = false
    ) throws -> [OCRTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fastMode ? .fast : .accurate
        request.usesLanguageCorrection = usesLanguageCorrection

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            return OCRTextObservation(
                text: top.string,
                confidence: top.confidence,
                normalizedBoundingBox: observation.boundingBox
            )
        }
    }
}

public protocol MouseClickDispatching: Sendable {
    func click(atScreenPoint point: CGPoint)
}

public final class SystemMouseClickDispatcher: MouseClickDispatching, Sendable {
    public init() {}

    public func click(atScreenPoint point: CGPoint) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let move = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        move?.post(tap: .cghidEventTap)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

public enum ScreenWatcherTargetKind: String, Sendable, Equatable, CaseIterable {
    case skipAd = "skip_ad"
    case skipIntro = "skip_intro"
    case dismissOverlay = "dismiss_overlay"
    case nextEpisode = "next_episode"

    public var signature: String { rawValue }

    public var actionKind: WatcherActionKind {
        switch self {
        case .skipAd: return .skipAdClick
        case .skipIntro: return .skipIntroClick
        case .dismissOverlay: return .overlayDismissed
        case .nextEpisode: return .nextEpisode
        }
    }

    public var roi: WatcherROI {
        switch self {
        case .skipAd, .skipIntro, .nextEpisode:
            return .bottomRightSkip
        case .dismissOverlay:
            return .centerModal
        }
    }
}

public struct ScreenWatcherMatch: Sendable, Equatable {
    public var kind: ScreenWatcherTargetKind
    public var matchedText: String
    public var confidence: Float
    public var roi: WatcherROI
    public var screenPoint: CGPoint

    public var signature: String { kind.signature }
    public var actionKind: WatcherActionKind { kind.actionKind }

    public init(
        kind: ScreenWatcherTargetKind,
        matchedText: String,
        confidence: Float,
        roi: WatcherROI,
        screenPoint: CGPoint
    ) {
        self.kind = kind
        self.matchedText = matchedText
        self.confidence = confidence
        self.roi = roi
        self.screenPoint = screenPoint
    }
}

public struct ScreenWatcherScanResult: Sendable, Equatable {
    public var status: ScreenWatcherStatus
    public var match: ScreenWatcherMatch?
    public var clicked: Bool
    public var skippedByFrameDiff: Bool
    public var blockedNonWhitelisted: Bool
    public var ocrInvoked: Bool
    public var actionRecord: WatcherActionRecord?

    public init(
        status: ScreenWatcherStatus,
        match: ScreenWatcherMatch? = nil,
        clicked: Bool = false,
        skippedByFrameDiff: Bool = false,
        blockedNonWhitelisted: Bool = false,
        ocrInvoked: Bool = false,
        actionRecord: WatcherActionRecord? = nil
    ) {
        self.status = status
        self.match = match
        self.clicked = clicked
        self.skippedByFrameDiff = skippedByFrameDiff
        self.blockedNonWhitelisted = blockedNonWhitelisted
        self.ocrInvoked = ocrInvoked
        self.actionRecord = actionRecord
    }
}

public final class VisionScreenWatcher: Sendable {
    private let screenCapture: any ScreenCapturing
    private let frameDiffDetector: any FrameDiffDetecting
    private let textRecognizer: any TextRecognizing
    private let mouseDispatcher: any MouseClickDispatching

    public init(
        screenCapture: any ScreenCapturing = ScreenCaptureKitProvider(),
        frameDiffDetector: any FrameDiffDetecting = FrameDiffDetector(),
        textRecognizer: any TextRecognizing = VisionTextRecognizer(),
        mouseDispatcher: any MouseClickDispatching = SystemMouseClickDispatcher()
    ) {
        self.screenCapture = screenCapture
        self.frameDiffDetector = frameDiffDetector
        self.textRecognizer = textRecognizer
        self.mouseDispatcher = mouseDispatcher
    }

    public func isAuthorized() -> Bool {
        screenCapture.isAuthorized()
    }

    public func resetFrameDiff() {
        frameDiffDetector.reset()
    }

    /// Crops `image` using `roi.normalizedTopLeftRect` in `CGImage`'s top-left pixel coordinate space.
    public static func cropImage(_ image: CGImage, to roi: WatcherROI) -> CGImage? {
        if roi == .fullFrame {
            return image
        }
        let rect = roi.pixelRect(forImageWidth: image.width, height: image.height)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return image.cropping(to: rect)
    }

    /// Maps a Vision bottom-left normalized bounding box inside `roi` back into Quartz top-left
    /// global screen coordinates defined by `screenBounds`.
    public static func screenPoint(
        forVisionBoundingBox boundingBox: CGRect,
        roi: WatcherROI,
        screenBounds: CGRect
    ) -> CGPoint {
        let roiRect = roi.normalizedTopLeftRect
        let centerInCropTopLeftX = boundingBox.midX
        let centerInCropTopLeftY = 1.0 - boundingBox.midY

        let fullFrameTopLeftX = roiRect.origin.x + centerInCropTopLeftX * roiRect.size.width
        let fullFrameTopLeftY = roiRect.origin.y + centerInCropTopLeftY * roiRect.size.height

        return CGPoint(
            x: screenBounds.origin.x + fullFrameTopLeftX * screenBounds.size.width,
            y: screenBounds.origin.y + fullFrameTopLeftY * screenBounds.size.height
        )
    }

    public func detectMatch(
        target: WatcherTargetInfo,
        config: WatcherConfiguration,
        forceScan: Bool = false
    ) async -> (match: ScreenWatcherMatch?, frame: CapturedScreenFrame?, status: ScreenWatcherStatus) {
        guard !Task.isCancelled else {
            return (nil, nil, .idle)
        }
        guard screenCapture.isAuthorized() else {
            return (nil, nil, .screenRecordingDenied)
        }

        let frame: CapturedScreenFrame
        do {
            frame = try await screenCapture.captureFrontmostWindowImage(
                bundleId: target.bundleId,
                windowTitle: target.windowTitle
            )
        } catch ScreenCaptureError.permissionDenied {
            return (nil, nil, .screenRecordingDenied)
        } catch {
            return (nil, nil, .captureFailed)
        }

        guard !Task.isCancelled else {
            return (nil, frame, .idle)
        }

        let detection = detectMatchInFrame(frame, config: config, forceScan: forceScan)
        return (detection.match, frame, detection.status)
    }

    public func detectAndEvaluate(
        target: WatcherTargetInfo,
        config: WatcherConfiguration,
        forceScan: Bool = false,
        canDispatchClick: @escaping @Sendable () -> Bool = { true }
    ) async -> ScreenWatcherScanResult {
        guard !Task.isCancelled else {
            return ScreenWatcherScanResult(status: .idle)
        }
        guard screenCapture.isAuthorized() else {
            return ScreenWatcherScanResult(status: .screenRecordingDenied)
        }

        let frame: CapturedScreenFrame
        do {
            frame = try await screenCapture.captureFrontmostWindowImage(
                bundleId: target.bundleId,
                windowTitle: target.windowTitle
            )
        } catch ScreenCaptureError.permissionDenied {
            return ScreenWatcherScanResult(status: .screenRecordingDenied)
        } catch {
            return ScreenWatcherScanResult(status: .captureFailed)
        }

        guard !Task.isCancelled else {
            return ScreenWatcherScanResult(status: .idle)
        }

        return scanFrame(
            frame,
            target: target,
            config: config,
            forceScan: forceScan,
            canDispatchClick: canDispatchClick
        )
    }

    public func scanFrame(
        _ frame: CapturedScreenFrame,
        target: WatcherTargetInfo,
        config: WatcherConfiguration,
        forceScan: Bool = false,
        canDispatchClick: @Sendable () -> Bool = { true }
    ) -> ScreenWatcherScanResult {
        let detection = detectMatchInFrame(frame, config: config, forceScan: forceScan)
        if let match = detection.match {
            return executeMatch(
                match,
                target: target,
                ocrInvoked: detection.ocrInvoked,
                canDispatchClick: canDispatchClick
            )
        }

        return ScreenWatcherScanResult(
            status: detection.status,
            match: nil,
            clicked: false,
            skippedByFrameDiff: detection.skippedByFrameDiff,
            blockedNonWhitelisted: false,
            ocrInvoked: detection.ocrInvoked,
            actionRecord: nil
        )
    }

    private func detectMatchInFrame(
        _ frame: CapturedScreenFrame,
        config: WatcherConfiguration,
        forceScan: Bool
    ) -> (status: ScreenWatcherStatus, match: ScreenWatcherMatch?, skippedByFrameDiff: Bool, ocrInvoked: Bool) {
        var bottomRightKinds: Set<ScreenWatcherTargetKind> = []
        if config.autoSkipAds { bottomRightKinds.insert(.skipAd) }
        if config.autoSkipIntro { bottomRightKinds.insert(.skipIntro) }

        var centerKinds: Set<ScreenWatcherTargetKind> = []
        if config.autoDismissOverlays { centerKinds.insert(.dismissOverlay) }

        var roiPlans: [(roi: WatcherROI, kinds: Set<ScreenWatcherTargetKind>)] = []
        if !bottomRightKinds.isEmpty {
            roiPlans.append((.bottomRightSkip, bottomRightKinds))
        }
        if !centerKinds.isEmpty {
            roiPlans.append((.centerModal, centerKinds))
        }

        guard !roiPlans.isEmpty else {
            return (.ready, nil, false, false)
        }

        var invokedOCR = false
        var checkedAnyROI = false

        for plan in roiPlans {
            guard !Task.isCancelled else {
                return (.idle, nil, false, invokedOCR)
            }

            if !forceScan {
                let changed = frameDiffDetector.hasMeaningfulChange(
                    image: frame.image,
                    roi: plan.roi,
                    threshold: config.frameDiffThreshold
                )
                if !changed {
                    continue
                }
            }
            checkedAnyROI = true

            guard !Task.isCancelled else {
                return (.idle, nil, false, invokedOCR)
            }

            guard let cropped = Self.cropImage(frame.image, to: plan.roi) else {
                continue
            }

            let observations: [OCRTextObservation]
            do {
                invokedOCR = true
                observations = try textRecognizer.recognizeText(
                    in: cropped,
                    usesLanguageCorrection: false,
                    fastMode: config.preferFastOCR
                )
            } catch {
                return (.captureFailed, nil, false, invokedOCR)
            }

            if let match = bestMatch(
                in: observations,
                roi: plan.roi,
                screenBounds: frame.screenBounds,
                allowedKinds: plan.kinds,
                confidenceThreshold: config.ocrConfidenceThreshold
            ) {
                return (.ready, match, false, invokedOCR)
            }
        }

        return (.ready, nil, !checkedAnyROI && !forceScan, invokedOCR)
    }

    /// Dedicated Tier 2 OCR lookup for `NextEpisodeResolver` Step 3 in the `.bottomRightSkip` ROI.
    public func findNextEpisodeTarget(
        frame: CapturedScreenFrame,
        config: WatcherConfiguration
    ) -> ScreenWatcherMatch? {
        guard !Task.isCancelled else { return nil }
        guard let cropped = Self.cropImage(frame.image, to: .bottomRightSkip) else {
            return nil
        }
        guard let observations = try? textRecognizer.recognizeText(
            in: cropped,
            usesLanguageCorrection: false,
            fastMode: config.preferFastOCR
        ) else {
            return nil
        }

        return bestMatch(
            in: observations,
            roi: .bottomRightSkip,
            screenBounds: frame.screenBounds,
            allowedKinds: [.nextEpisode],
            confidenceThreshold: config.ocrConfidenceThreshold
        )
    }

    public func clickMatch(
        _ match: ScreenWatcherMatch,
        target: WatcherTargetInfo,
        canDispatchClick: @Sendable () -> Bool = { true }
    ) -> ScreenWatcherScanResult {
        executeMatch(match, target: target, ocrInvoked: true, canDispatchClick: canDispatchClick)
    }

    private func executeMatch(
        _ match: ScreenWatcherMatch,
        target: WatcherTargetInfo,
        ocrInvoked: Bool,
        canDispatchClick: @Sendable () -> Bool = { true }
    ) -> ScreenWatcherScanResult {
        guard !Task.isCancelled, canDispatchClick() else {
            return ScreenWatcherScanResult(
                status: .ready,
                match: match,
                clicked: false,
                skippedByFrameDiff: false,
                blockedNonWhitelisted: false,
                ocrInvoked: ocrInvoked,
                actionRecord: nil
            )
        }

        guard target.isWhitelisted else {
            let record = WatcherActionRecord(
                kind: .blockedNonWhitelisted,
                summary: "Blocked OCR \(match.signature) click on non-whitelisted app \(target.displayName)",
                shortLabel: "BLOCKED",
                tier: .tier2OCR,
                targetBundleId: target.bundleId
            )
            return ScreenWatcherScanResult(
                status: .ready,
                match: match,
                clicked: false,
                skippedByFrameDiff: false,
                blockedNonWhitelisted: true,
                ocrInvoked: ocrInvoked,
                actionRecord: record
            )
        }

        guard !Task.isCancelled, canDispatchClick() else {
            return ScreenWatcherScanResult(
                status: .ready,
                match: match,
                clicked: false,
                skippedByFrameDiff: false,
                blockedNonWhitelisted: false,
                ocrInvoked: ocrInvoked,
                actionRecord: nil
            )
        }

        mouseDispatcher.click(atScreenPoint: match.screenPoint)
        let record = WatcherActionRecord(
            kind: match.actionKind,
            summary: "OCR clicked \"\(match.matchedText)\" in \(target.displayName)",
            shortLabel: shortLabel(for: match.kind),
            tier: .tier2OCR,
            targetBundleId: target.bundleId
        )
        return ScreenWatcherScanResult(
            status: .ready,
            match: match,
            clicked: true,
            skippedByFrameDiff: false,
            blockedNonWhitelisted: false,
            ocrInvoked: ocrInvoked,
            actionRecord: record
        )
    }

    private func bestMatch(
        in observations: [OCRTextObservation],
        roi: WatcherROI,
        screenBounds: CGRect,
        allowedKinds: Set<ScreenWatcherTargetKind>,
        confidenceThreshold: Double
    ) -> ScreenWatcherMatch? {
        var candidates: [ScreenWatcherMatch] = []
        let minConfidence = Float(confidenceThreshold)
        for observation in observations {
            guard observation.confidence >= minConfidence else {
                continue
            }
            guard let kind = classify(text: observation.text, allowedKinds: allowedKinds) else {
                continue
            }
            let point = Self.screenPoint(
                forVisionBoundingBox: observation.normalizedBoundingBox,
                roi: roi,
                screenBounds: screenBounds
            )
            candidates.append(
                ScreenWatcherMatch(
                    kind: kind,
                    matchedText: observation.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    confidence: observation.confidence,
                    roi: roi,
                    screenPoint: point
                )
            )
        }

        let priority: [ScreenWatcherTargetKind] = [.skipAd, .skipIntro, .nextEpisode, .dismissOverlay]
        for kind in priority {
            if let bestForKind = candidates
                .filter({ $0.kind == kind })
                .max(by: { $0.confidence < $1.confidence }) {
                return bestForKind
            }
        }
        return nil
    }

    private func classify(
        text: String,
        allowedKinds: Set<ScreenWatcherTargetKind>
    ) -> ScreenWatcherTargetKind? {
        let normalized = AXTargetMatcher.normalizeText(text)
        guard !normalized.isEmpty else { return nil }

        // Check Skip Intro before Skip Ad so "skip intro" is never misclassified as Skip Ad.
        if allowedKinds.contains(.skipIntro), AXTargetMatcher.matchesSkipIntro(normalized) {
            return .skipIntro
        }
        if allowedKinds.contains(.skipAd), AXTargetMatcher.matchesSkipAd(normalized) {
            return .skipAd
        }
        if allowedKinds.contains(.nextEpisode), Self.matchesOCRNextEpisode(normalized) {
            return .nextEpisode
        }
        if allowedKinds.contains(.dismissOverlay), AXTargetMatcher.matchesDismissOverlay(normalized) {
            return .dismissOverlay
        }
        return nil
    }

    static func matchesOCRNextEpisode(_ normalized: String) -> Bool {
        let phrases = ["next episode", "next ep", "watch next", "play next", "next"]
        return phrases.contains(where: { normalized == $0 || normalized.hasPrefix($0 + " ") })
    }

    private func shortLabel(for kind: ScreenWatcherTargetKind) -> String {
        switch kind {
        case .skipAd: return "SKIP AD"
        case .skipIntro: return "SKIP INTRO"
        case .dismissOverlay: return "DISMISS"
        case .nextEpisode: return "NEXT EP"
        }
    }
}
