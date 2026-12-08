import CoreGraphics
import Foundation

public protocol FrameDiffDetecting: Sendable {
    func hasMeaningfulChange(image: CGImage, roi: WatcherROI, threshold: Double) -> Bool
    func reset()
}

extension WatcherROI {
    /// Pixel-space rectangle in top-left `CGImage.cropping(to:)` coordinates.
    public func pixelRect(forImageWidth width: Int, height: Int) -> CGRect {
        guard width > 0, height > 0 else { return .zero }
        let norm = normalizedTopLeftRect
        let x = max(0, min(width - 1, Int((norm.origin.x * CGFloat(width)).rounded(.down))))
        let y = max(0, min(height - 1, Int((norm.origin.y * CGFloat(height)).rounded(.down))))
        let maxW = width - x
        let maxH = height - y
        let w = max(1, min(maxW, Int((norm.size.width * CGFloat(width)).rounded())))
        let h = max(1, min(maxH, Int((norm.size.height * CGFloat(height)).rounded())))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// Downsamples an ROI crop to a small grayscale grid and computes normalized
/// mean absolute difference against the previous frame for that ROI.
public final class FrameDiffDetector: FrameDiffDetecting, @unchecked Sendable {
    public let gridWidth: Int
    public let gridHeight: Int

    private let lock = NSLock()
    private var previousSamples: [WatcherROI: [UInt8]] = [:]

    public init(gridWidth: Int = 32, gridHeight: Int = 18) {
        self.gridWidth = max(1, gridWidth)
        self.gridHeight = max(1, gridHeight)
    }

    public func hasMeaningfulChange(image: CGImage, roi: WatcherROI, threshold: Double) -> Bool {
        let cropped: CGImage
        if roi == .fullFrame {
            cropped = image
        } else {
            let cropRect = roi.pixelRect(forImageWidth: image.width, height: image.height)
            guard cropRect.width > 0, cropRect.height > 0,
                  let subImage = image.cropping(to: cropRect) else {
                return true
            }
            cropped = subImage
        }

        guard let current = downsampleGrayscale(cropped) else {
            return true
        }

        let clampedThreshold = max(0.0, threshold)

        lock.lock()
        defer { lock.unlock() }

        guard let previous = previousSamples[roi], previous.count == current.count else {
            previousSamples[roi] = current
            return true
        }

        var totalAbsDiff: Int = 0
        for index in 0..<current.count {
            totalAbsDiff += abs(Int(current[index]) - Int(previous[index]))
        }

        let normalizedDiff = Double(totalAbsDiff) / Double(current.count * 255)
        if normalizedDiff >= clampedThreshold {
            previousSamples[roi] = current
            return true
        }
        return false
    }

    public func reset() {
        lock.lock()
        previousSamples.removeAll()
        lock.unlock()
    }

    private func downsampleGrayscale(_ image: CGImage) -> [UInt8]? {
        let count = gridWidth * gridHeight
        var buffer = [UInt8](repeating: 0, count: count)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let created = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: gridWidth,
                      height: gridHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: gridWidth,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight))
            return true
        }
        return created ? buffer : nil
    }
}
