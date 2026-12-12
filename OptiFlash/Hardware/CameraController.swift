import AVFoundation
import Combine
import OptiFlashCore
import UIKit

struct CameraFormatOption: Identifiable, Hashable {
    let formatIndex: Int
    let width: Int32
    let height: Int32
    let fps: Double
    let pixelFormat: OSType
    var id: String { "\(formatIndex)-\(Int(fps))" }
    var fullRange: Bool { pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange }
    var pixelFormatName: String { fullRange ? "420f (full range)" : "420v (video range)" }
    var label: String { "\(Int(fps)) fps · \(width)×\(height)" }
}

enum ExposureChoice: String, CaseIterable, Identifiable, Codable {
    case auto
    case short
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto (locked at start)"
        case .short: return "Short (≤¼ symbol)"
        }
    }
}

/// Rear wide camera capture for RX. Session work runs on `sessionQueue`,
/// frame processing on `videoQueue`; nothing per-frame touches the main
/// actor. UI snapshots are published at ~10 Hz. No video is recorded.
final class CameraController: NSObject, ObservableObject {
    @Published private(set) var authorization: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var isRunning = false
    @Published private(set) var formatOptions: [CameraFormatOption] = []
    @Published private(set) var activeOption: CameraFormatOption?
    @Published private(set) var exposureCustomSupported = false
    @Published private(set) var exposureChoice: ExposureChoice = .auto
    @Published private(set) var zoomFactor: Double = 1
    @Published private(set) var maxZoom: Double = 1
    @Published var roiLocked = false
    @Published private(set) var roiCenter: CGPoint?
    @Published private(set) var snapshot = ReceiverSnapshot()
    @Published private(set) var lastError: String?
    @Published private(set) var isRecording = false
    @Published private(set) var roiCrossCheckDeviation: Double?

    let session = AVCaptureSession()
    weak var previewLayer: AVCaptureVideoPreviewLayer?
    var onAutoComplete: ((String) -> Void)?
    var onInterruption: ((String) -> Void)?
    var onWarning: ((String) -> Void)?

    static let roiSidePoints: CGFloat = 56

    private let sessionQueue = DispatchQueue(label: "OptiFlash.camera.session")
    private let videoQueue = DispatchQueue(label: "OptiFlash.camera.video", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var observers: [NSObjectProtocol] = []
    private var symbolRateForExposure: Double = 10
    private var previewLayerSize: CGSize = .zero
    private(set) var focusLocked = false
    private(set) var whiteBalanceLocked = false
    private(set) var exposureModeDescription = "continuous auto"
    private(set) var roiDevicePoint = PreviewGeometry.Point(x: 0.5, y: 0.5)

    // Shared with the video queue under a lock.
    private let roiLock = NSLock()
    private var roiRect: PixelRect?

    // Confined to videoQueue.
    private var pipeline: ReceiverPipeline?
    private var recordingActive = false
    private var frameIndex = 0
    private var lastPublish: UInt64 = 0
    private var autoCompleteFired = false

    var currentROI: PixelRect? {
        roiLock.lock(); defer { roiLock.unlock() }
        return roiRect
    }

    // MARK: Permission and lifecycle

    func requestAccess() {
        AVCaptureDevice.requestAccess(for: .video) { _ in
            DispatchQueue.main.async { self.authorization = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }

    func refreshAuthorization() {
        authorization = AVCaptureDevice.authorizationStatus(for: .video)
    }

    func startPreview(preferredFPS: Double?, thresholdMode: ThresholdMode) {
        if DeviceInfo.isSimulator {
            lastError = "Camera hardware is unavailable in Simulator. Install on an iPhone."
            return
        }
        refreshAuthorization()
        guard authorization == .authorized else {
            if authorization == .notDetermined { requestAccess() }
            return
        }
        sessionQueue.async {
            self.configureIfNeeded()
            guard let device = self.device else { return }
            if self.activeOptionOnQueue == nil, let option = self.preferredOption(preferredFPS) {
                self.apply(option: option, device: device)
            }
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async { self.isRunning = running }
        }
        videoQueue.async {
            if !self.recordingActive {
                self.pipeline = ReceiverPipeline(configuration: nil, thresholdMode: thresholdMode,
                                                 expectedFrameInterval: nil)
            }
        }
    }

    func stopPreview() {
        guard !isRecording else { return }
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.isRunning = false }
        }
        videoQueue.async { if !self.recordingActive { self.pipeline = nil } }
    }

    private var activeOptionOnQueue: CameraFormatOption?

    private func configureIfNeeded() {
        guard !configured else { return }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            DispatchQueue.main.async { self.lastError = "No rear wide camera found." }
            return
        }
        session.beginConfiguration()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) { session.addInput(input) }
        } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { self.lastError = "Camera input failed: \(error.localizedDescription)" }
            return
        }
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        self.device = device
        configured = true
        let options = Self.discoverFormats(device: device)
        let customExposure = device.isExposureModeSupported(.custom)
        DispatchQueue.main.async {
            self.formatOptions = options
            self.exposureCustomSupported = customExposure
            if options.isEmpty { self.lastError = "No 4:2:0 bi-planar video format found." }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).map { "camera interrupted (reason \($0))" } ?? "camera interrupted"
            self?.onInterruption?(reason)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            self?.lastError = "Camera runtime error: \(error?.localizedDescription ?? "unknown")"
            self?.onInterruption?("camera runtime error")
        })
    }

    /// Picks, for each of 30/60/120/240 fps, a supported 420f/420v format:
    /// full range first, then >= 1280 px wide, then smallest area.
    static func discoverFormats(device: AVCaptureDevice) -> [CameraFormatOption] {
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let video = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var options: [CameraFormatOption] = []
        for target in [30.0, 60.0, 120.0, 240.0] {
            var best: (score: (Int, Int, Int32), option: CameraFormatOption)?
            for (index, format) in device.formats.enumerated() {
                let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                guard subtype == full || subtype == video else { continue }
                guard format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= target + 0.01 && $0.maxFrameRate >= target - 0.01 }) else { continue }
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard dims.width >= 640 else { continue }
                let score = (subtype == full ? 0 : 1, dims.width >= 1280 ? 0 : 1, dims.width * dims.height)
                let option = CameraFormatOption(formatIndex: index, width: dims.width, height: dims.height, fps: target, pixelFormat: subtype)
                if best == nil || score < best!.score { best = (score, option) }
            }
            if let best { options.append(best.option) }
        }
        return options
    }

    private func preferredOption(_ fps: Double?) -> CameraFormatOption? {
        guard let device else { return nil }
        let options = Self.discoverFormats(device: device)
        if let fps, let match = options.first(where: { $0.fps == fps }) { return match }
        return options.last
    }

    func select(option: CameraFormatOption) {
        guard !isRecording else { return }
        sessionQueue.async {
            guard let device = self.device else { return }
            self.apply(option: option, device: device)
        }
    }

    private func apply(option: CameraFormatOption, device: AVCaptureDevice) {
        guard option.formatIndex < device.formats.count else { return }
        let format = device.formats[option.formatIndex]
        if output.availableVideoPixelFormatTypes.contains(option.pixelFormat) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: option.pixelFormat]
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(option.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let maxZoom = min(Double(format.videoMaxZoomFactor), 4)
            device.videoZoomFactor = CGFloat(min(max(zoomOnQueue, 1), maxZoom))
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            device.unlockForConfiguration()
            activeOptionOnQueue = option
            DispatchQueue.main.async {
                self.activeOption = option
                self.maxZoom = maxZoom
                self.zoomFactor = Double(device.videoZoomFactor)
                self.recomputeROI()
            }
        } catch {
            DispatchQueue.main.async { self.lastError = "Format configuration failed: \(error.localizedDescription)" }
        }
    }

    private var zoomOnQueue: Double = 1

    func setZoom(_ value: Double) {
        guard !isRecording else { return }
        sessionQueue.async {
            guard let device = self.device else { return }
            let clamped = min(max(value, 1), min(Double(device.activeFormat.videoMaxZoomFactor), 4))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = CGFloat(clamped)
                device.unlockForConfiguration()
                self.zoomOnQueue = clamped
                DispatchQueue.main.async { self.zoomFactor = clamped; self.recomputeROI() }
            } catch {
                DispatchQueue.main.async { self.lastError = "Zoom failed: \(error.localizedDescription)" }
            }
        }
    }

    func setExposureChoice(_ choice: ExposureChoice) {
        guard !isRecording else { return }
        exposureChoice = choice
    }

    // MARK: ROI

    /// Moves the ROI to a preview point (direct finger tracking). Core
    /// PreviewGeometry maps layer -> buffer; at zoom 1 it is cross-checked
    /// against AVCaptureVideoPreviewLayer.captureDevicePointConverted.
    func setROI(layerPoint: CGPoint, layerSize: CGSize) {
        guard !roiLocked || roiCenter == nil else { return }
        previewLayerSize = layerSize
        roiCenter = CGPoint(x: min(max(layerPoint.x, 0), layerSize.width), y: min(max(layerPoint.y, 0), layerSize.height))
        recomputeROI()
    }

    private func recomputeROI() {
        guard let option = activeOption, let center = roiCenter, previewLayerSize.width > 0 else { return }
        let geometry = PreviewGeometry(layerSize: .init(width: previewLayerSize.width, height: previewLayerSize.height),
                                       bufferSize: .init(width: Double(option.width), height: Double(option.height)),
                                       rotationDegrees: 90, mirrored: false)
        let rect = geometry.bufferROI(center: .init(x: center.x, y: center.y), sidePoints: Self.roiSidePoints)
        roiDevicePoint = geometry.devicePoint(fromLayerPoint: .init(x: center.x, y: center.y))
        if zoomFactor == 1, let layer = previewLayer, layer.bounds.size == previewLayerSize {
            let apple = layer.captureDevicePointConverted(fromLayerPoint: center)
            let dx = Double(apple.x) - roiDevicePoint.x
            let dy = Double(apple.y) - roiDevicePoint.y
            let deviation = (dx * dx + dy * dy).squareRoot()
            roiCrossCheckDeviation = deviation
            if deviation > 0.02 { onWarning?(String(format: "ROI mapping cross-check deviation %.3f (normalized)", deviation)) }
        } else {
            roiCrossCheckDeviation = nil
        }
        roiLock.lock()
        roiRect = rect
        roiLock.unlock()
    }

    // MARK: Recording

    func startRecording(configuration: TestConfiguration, thresholdMode: ThresholdMode, messageMode: Bool = false) {
        guard let option = activeOption else { return }
        isRecording = true
        symbolRateForExposure = Double(configuration.symbolRate)
        let choice = exposureChoice
        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                var exposure = "continuous auto"
                if choice == .short, device.isExposureModeSupported(.custom) {
                    let format = device.activeFormat
                    let target = min(0.25 / self.symbolRateForExposure, 0.25 / option.fps)
                    let minimum = format.minExposureDuration.seconds
                    let maximum = format.maxExposureDuration.seconds
                    let seconds = min(max(target, minimum), maximum)
                    let currentSeconds = device.exposureDuration.seconds
                    var iso = device.iso * Float(max(currentSeconds, 1e-6) / seconds)
                    iso = min(max(iso, format.minISO), format.maxISO)
                    device.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000), iso: iso, completionHandler: nil)
                    exposure = "custom short"
                } else if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                    exposure = "auto then locked at start"
                }
                var focus = false
                var whiteBalance = false
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked; focus = true }
                if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked; whiteBalance = true }
                device.unlockForConfiguration()
                DispatchQueue.main.async {
                    self.exposureModeDescription = exposure
                    self.focusLocked = focus
                    self.whiteBalanceLocked = whiteBalance
                }
            } catch {
                DispatchQueue.main.async { self.onWarning?("Could not lock camera settings: \(error.localizedDescription)") }
            }
        }
        let interval = 1.0 / option.fps
        videoQueue.async {
            self.pipeline = ReceiverPipeline(configuration: configuration, thresholdMode: thresholdMode,
                                             expectedFrameInterval: interval, messageMode: messageMode)
            self.recordingActive = true
            self.autoCompleteFired = false
            self.frameIndex = 0
        }
    }

    /// Ends recording and returns what was observed (also after failures).
    func finishRecording(thresholdMode: ThresholdMode, completion: @escaping (ReceiverRecord?) -> Void) {
        videoQueue.async {
            let record = self.recordingActive ? self.pipeline?.finish() : nil
            self.recordingActive = false
            self.pipeline = ReceiverPipeline(configuration: nil, thresholdMode: thresholdMode, expectedFrameInterval: nil)
            DispatchQueue.main.async {
                self.isRecording = false
                completion(record)
            }
        }
        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func updateMonitorThreshold(_ mode: ThresholdMode) {
        videoQueue.async {
            guard !self.recordingActive, self.pipeline != nil else { return }
            self.pipeline = ReceiverPipeline(configuration: nil, thresholdMode: mode, expectedFrameInterval: nil)
        }
    }

    func cameraContext() -> CameraContext? {
        guard let option = activeOption, let device else { return nil }
        return CameraContext(deviceName: device.localizedName, formatWidth: Int(option.width), formatHeight: Int(option.height),
                             pixelFormat: option.pixelFormatName, requestedFPS: option.fps,
                             configuredMinFrameDuration: device.activeVideoMinFrameDuration.seconds,
                             configuredMaxFrameDuration: device.activeVideoMaxFrameDuration.seconds,
                             exposureMode: exposureModeDescription,
                             exposureDurationSeconds: device.exposureDuration.seconds.isFinite ? device.exposureDuration.seconds : nil,
                             iso: Double(device.iso), focusLocked: focusLocked, whiteBalanceLocked: whiteBalanceLocked,
                             zoomFactor: zoomFactor, roi: currentROI ?? PixelRect(x: 0, y: 0, width: 0, height: 0),
                             roiDevicePoint: roiDevicePoint, roiCrossCheckDeviation: roiCrossCheckDeviation)
    }

    private func publishIfDue(_ now: UInt64) {
        guard let pipeline, now &- lastPublish >= 100_000_000 else { return }
        lastPublish = now
        let snapshot = pipeline.snapshot
        var reason: String?
        if recordingActive && !autoCompleteFired, let completion = pipeline.completionReason() {
            autoCompleteFired = true
            reason = completion
        }
        DispatchQueue.main.async {
            self.snapshot = snapshot
            if let reason { self.onAutoComplete?(reason) }
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let arrival = DispatchTime.now().uptimeNanoseconds
        guard let pipeline, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        roiLock.lock()
        let roi = roiRect
        roiLock.unlock()
        guard let roi else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let range: LumaRange = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? .full : .video
        guard let measurement = LumaSampler.measure(base: UnsafeRawPointer(base), width: width, height: height,
                                                    bytesPerRow: bytesPerRow, roi: roi,
                                                    ringWidth: max(4, roi.width / 2), ringGap: max(2, roi.width / 4),
                                                    range: range) else { return }
        var exposure: Double?
        var iso: Double?
        if let device {
            let seconds = device.exposureDuration.seconds
            exposure = seconds.isFinite ? seconds : nil
            iso = Double(device.iso)
        }
        pipeline.ingest(FrameInput(frameIndex: frameIndex, ptsSeconds: pts, arrivalNanoseconds: arrival,
                                   measurement: measurement, exposureSeconds: exposure, iso: iso))
        frameIndex += 1
        publishIfDue(arrival)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let arrival = DispatchTime.now().uptimeNanoseconds
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil) as? String
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        pipeline?.noteDrop(ptsSeconds: pts.isValid ? pts.seconds : nil, arrivalNanoseconds: arrival, reason: reason ?? "unknown")
    }
}
