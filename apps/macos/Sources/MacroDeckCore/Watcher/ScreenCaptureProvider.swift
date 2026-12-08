import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct CapturedScreenFrame: @unchecked Sendable, Equatable {
    public let image: CGImage
    public let screenBounds: CGRect
    public let backingScale: CGFloat

    public init(image: CGImage, screenBounds: CGRect, backingScale: CGFloat = 1.0) {
        self.image = image
        self.screenBounds = screenBounds
        self.backingScale = max(1.0, backingScale)
    }

    public static func == (lhs: CapturedScreenFrame, rhs: CapturedScreenFrame) -> Bool {
        lhs.image === rhs.image
            && lhs.screenBounds == rhs.screenBounds
            && lhs.backingScale == rhs.backingScale
    }
}

public enum ScreenCaptureError: Error, Sendable, Equatable {
    case permissionDenied
    case windowNotFound(bundleId: String)
    case captureFailed(String)
}

public protocol ScreenCapturing: Sendable {
    func isAuthorized() -> Bool
    func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame
}

/// Captures the target window on macOS 14+ using ScreenCaptureKit (`SCScreenshotManager`)
/// without deprecated `CGWindowListCreateImage` calls.
public final class ScreenCaptureKitProvider: ScreenCapturing, @unchecked Sendable {
    public init() {}

    public func isAuthorized() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func captureFrontmostWindowImage(bundleId: String, windowTitle: String?) async throws -> CapturedScreenFrame {
        guard isAuthorized() else {
            throw ScreenCaptureError.permissionDenied
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed("SCShareableContent failed: \(error.localizedDescription)")
        }

        let candidates = content.windows.filter { window in
            window.owningApplication?.bundleIdentifier == bundleId
                && window.isOnScreen
                && window.windowLayer == 0
                && window.frame.width >= 100
                && window.frame.height >= 100
        }

        guard let targetWindow = selectBestWindow(from: candidates, windowTitle: windowTitle) else {
            throw ScreenCaptureError.windowNotFound(bundleId: bundleId)
        }

        let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
        let scale = resolveBackingScale(for: targetWindow, filter: filter, displays: content.displays)

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = max(1, Int((targetWindow.frame.width * scale).rounded()))
        streamConfig.height = max(1, Int((targetWindow.frame.height * scale).rounded()))
        streamConfig.showsCursor = false
        streamConfig.scalesToFit = false

        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: streamConfig
            )
            return CapturedScreenFrame(
                image: image,
                screenBounds: targetWindow.frame,
                backingScale: scale
            )
        } catch {
            throw ScreenCaptureError.captureFailed("SCScreenshotManager failed: \(error.localizedDescription)")
        }
    }

    private func selectBestWindow(from windows: [SCWindow], windowTitle: String?) -> SCWindow? {
        guard !windows.isEmpty else { return nil }
        if let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            if let exact = windows.first(where: { $0.title == title }) {
                return exact
            }
            if let partial = windows.first(where: { $0.title?.localizedCaseInsensitiveContains(title) == true }) {
                return partial
            }
        }
        return windows.max(by: { lhs, rhs in
            (lhs.frame.width * lhs.frame.height) < (rhs.frame.width * rhs.frame.height)
        })
    }

    private func resolveBackingScale(
        for window: SCWindow,
        filter: SCContentFilter,
        displays: [SCDisplay]
    ) -> CGFloat {
        let filterScale = CGFloat(filter.pointPixelScale)
        if filterScale >= 1.0 {
            return filterScale
        }
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        if let display = displays.first(where: { $0.frame.contains(center) }) ?? displays.first,
           display.frame.width > 0,
           let mode = CGDisplayCopyDisplayMode(display.displayID) {
            let ratio = CGFloat(mode.pixelWidth) / display.frame.width
            if ratio >= 1.0 {
                return ratio
            }
        }
        return 1.0
    }
}
