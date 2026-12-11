import Foundation

/// Pure geometry for mapping a point in an aspect-fill preview to the
/// unrotated capture buffer. Convention matches AVFoundation's "device point of
/// interest": (0,0) top-left, (1,1) bottom-right of the sensor in its native
/// landscape orientation, which is also the orientation of an unrotated
/// AVCaptureVideoDataOutput buffer from the back camera.
///
/// The app uses AVCaptureVideoPreviewLayer.captureDevicePointConverted as the
/// runtime authority and cross-checks it against this model (logged as a
/// warning if they disagree); unit tests exercise this model.
public struct PreviewGeometry: Equatable, Sendable {
    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    /// Preview layer bounds in points.
    public var layerSize: Size
    /// Capture buffer dimensions in pixels, native (landscape) orientation.
    public var bufferSize: Size
    /// Clockwise rotation applied to the preview connection: 0, 90, 180 or 270.
    public var rotationDegrees: Int
    public var mirrored: Bool

    public init(layerSize: Size, bufferSize: Size, rotationDegrees: Int = 90, mirrored: Bool = false) {
        self.layerSize = layerSize
        self.bufferSize = bufferSize
        self.rotationDegrees = rotationDegrees
        self.mirrored = mirrored
    }

    private var rotatedBufferSize: Size {
        rotationDegrees % 180 == 0 ? bufferSize : Size(width: bufferSize.height, height: bufferSize.width)
    }

    /// Layer points per rotated-buffer pixel (aspect fill = larger scale).
    public var scale: Double {
        let rotated = rotatedBufferSize
        return max(layerSize.width / rotated.width, layerSize.height / rotated.height)
    }

    /// Layer point -> normalized device point (0...1 in buffer orientation).
    public func devicePoint(fromLayerPoint point: Point) -> Point {
        let rotated = rotatedBufferSize
        let s = scale
        let displayedWidth = rotated.width * s
        let displayedHeight = rotated.height * s
        let offsetX = (displayedWidth - layerSize.width) / 2
        let offsetY = (displayedHeight - layerSize.height) / 2
        var u = (point.x + offsetX) / displayedWidth
        let v = (point.y + offsetY) / displayedHeight
        if mirrored { u = 1 - u }
        switch ((rotationDegrees % 360) + 360) % 360 {
        case 90: return Point(x: v, y: 1 - u)
        case 180: return Point(x: 1 - u, y: 1 - v)
        case 270: return Point(x: 1 - v, y: u)
        default: return Point(x: u, y: v)
        }
    }

    /// Normalized device point -> layer point (inverse of devicePoint(fromLayerPoint:)).
    public func layerPoint(fromDevicePoint point: Point) -> Point {
        var u: Double
        let v: Double
        switch ((rotationDegrees % 360) + 360) % 360 {
        case 90: u = 1 - point.y; v = point.x
        case 180: u = 1 - point.x; v = 1 - point.y
        case 270: u = point.y; v = 1 - point.x
        default: u = point.x; v = point.y
        }
        if mirrored { u = 1 - u }
        let rotated = rotatedBufferSize
        let s = scale
        let offsetX = (rotated.width * s - layerSize.width) / 2
        let offsetY = (rotated.height * s - layerSize.height) / 2
        return Point(x: u * rotated.width * s - offsetX, y: v * rotated.height * s - offsetY)
    }

    /// Square ROI of `sidePoints` layer points centred at `center`, in buffer pixels.
    public func bufferROI(center: Point, sidePoints: Double) -> PixelRect {
        let device = devicePoint(fromLayerPoint: center)
        let sidePixels = max(2, Int((sidePoints / scale).rounded()))
        let cx = device.x * bufferSize.width
        let cy = device.y * bufferSize.height
        return PixelRect(x: Int((cx - Double(sidePixels) / 2).rounded()),
                         y: Int((cy - Double(sidePixels) / 2).rounded()),
                         width: sidePixels, height: sidePixels)
    }
}
