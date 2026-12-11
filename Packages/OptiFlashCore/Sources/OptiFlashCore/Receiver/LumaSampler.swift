import Foundation

public struct PixelRect: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func clamped(width bufferWidth: Int, height bufferHeight: Int) -> PixelRect {
        let x0 = min(max(x, 0), bufferWidth)
        let y0 = min(max(y, 0), bufferHeight)
        let x1 = min(max(x + width, 0), bufferWidth)
        let y1 = min(max(y + height, 0), bufferHeight)
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    public func insetBy(_ amount: Int) -> PixelRect {
        PixelRect(x: x + amount, y: y + amount, width: width - 2 * amount, height: height - 2 * amount)
    }

    public func contains(x px: Int, y py: Int) -> Bool {
        px >= x && px < x + width && py >= y && py < y + height
    }
}

/// Y-plane range of the bi-planar 4:2:0 buffer ('420f' full, '420v' video).
public enum LumaRange: String, Codable, Sendable {
    case full
    case video

    /// Normalized 0...1 luma.
    public func normalize(_ value: Double) -> Double {
        switch self {
        case .full: return min(max(value / 255.0, 0), 1)
        case .video: return min(max((value - 16.0) / 219.0, 0), 1)
        }
    }

    public var clipLevel: UInt8 {
        switch self {
        case .full: return 250
        case .video: return 233
        }
    }
}

public struct LumaMeasurement: Equatable, Sendable {
    /// Mean normalized luma inside the ROI.
    public let roiLuma: Double
    /// Mean normalized luma of a ring around the ROI (nil if the ring is off-frame).
    public let backgroundLuma: Double?
    /// Fraction of ROI pixels at or above the clip level.
    public let clippedFraction: Double
    public let roiPixelCount: Int
    public let backgroundPixelCount: Int

    public init(roiLuma: Double, backgroundLuma: Double?, clippedFraction: Double,
                roiPixelCount: Int, backgroundPixelCount: Int) {
        self.roiLuma = roiLuma
        self.backgroundLuma = backgroundLuma
        self.clippedFraction = clippedFraction
        self.roiPixelCount = roiPixelCount
        self.backgroundPixelCount = backgroundPixelCount
    }
}

/// Reads the native Y plane directly (honouring bytesPerRow stride).
public enum LumaSampler {
    /// - Parameters:
    ///   - roi: ROI in Y-plane pixel coordinates (unrotated buffer orientation).
    ///   - ringWidth: width in pixels of the background reference ring.
    ///   - ringGap: pixels between the ROI and the ring, to limit flare bleed.
    public static func measure(base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                               roi: PixelRect, ringWidth: Int, ringGap: Int, range: LumaRange,
                               backgroundStride: Int = 3) -> LumaMeasurement? {
        let inner = roi.clamped(width: width, height: height)
        guard !inner.isEmpty, bytesPerRow >= width else { return nil }
        let clip = range.clipLevel
        var sum = 0
        var clipped = 0
        for row in inner.y..<(inner.y + inner.height) {
            let rowPointer = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for column in inner.x..<(inner.x + inner.width) {
                let value = rowPointer[column]
                sum += Int(value)
                if value >= clip { clipped += 1 }
            }
        }
        let count = inner.width * inner.height
        let excluded = roi.insetBy(-ringGap)
        let outer = roi.insetBy(-(ringGap + ringWidth)).clamped(width: width, height: height)
        var backgroundSum = 0
        var backgroundCount = 0
        let step = max(1, backgroundStride)
        if !outer.isEmpty && ringWidth > 0 {
            var row = outer.y
            while row < outer.y + outer.height {
                let rowPointer = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                var column = outer.x
                while column < outer.x + outer.width {
                    if !excluded.contains(x: column, y: row) {
                        backgroundSum += Int(rowPointer[column])
                        backgroundCount += 1
                    }
                    column += step
                }
                row += step
            }
        }
        let background: Double? = backgroundCount > 0
            ? range.normalize(Double(backgroundSum) / Double(backgroundCount)) : nil
        return LumaMeasurement(roiLuma: range.normalize(Double(sum) / Double(count)),
                               backgroundLuma: background,
                               clippedFraction: Double(clipped) / Double(count),
                               roiPixelCount: count,
                               backgroundPixelCount: backgroundCount)
    }
}
