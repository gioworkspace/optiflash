import AVFoundation
import OptiFlashCore

enum TorchError: Error, CustomStringConvertible {
    case noTorch
    case unavailable
    case modeUnsupported
    var description: String {
        switch self {
        case .noTorch: return "device has no torch"
        case .unavailable: return "torch unavailable"
        case .modeUnsupported: return "torch ON mode unsupported"
        }
    }
}

/// Documented AVCaptureDevice torch API only. Reported state is what the API
/// says, never a physical LED measurement.
final class AVTorchDriver: TorchDriving {
    let device: AVCaptureDevice
    private var locked = false

    static func rearTorchDevice() -> AVCaptureDevice? {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device, device.hasTorch else { return nil }
        return device
    }

    init?() {
        guard let device = Self.rearTorchDevice() else { return nil }
        self.device = device
    }

    func prepare() throws {
        guard device.hasTorch else { throw TorchError.noTorch }
        try device.lockForConfiguration()
        locked = true
        guard device.isTorchAvailable else { throw TorchError.unavailable }
        guard device.isTorchModeSupported(.on), device.isTorchModeSupported(.off) else { throw TorchError.modeUnsupported }
        if device.torchMode != .off { device.torchMode = .off }
    }

    func setTorch(on: Bool, level: Double) throws {
        if on {
            let clamped = Float(min(max(level, TestConfiguration.minimumTorchLevel), 1.0))
            try device.setTorchModeOn(level: min(clamped, AVCaptureDevice.maxAvailableTorchLevel))
        } else {
            device.torchMode = .off
        }
    }

    func reportedTorchIsOn() -> Bool? { device.isTorchActive }

    func isTorchAvailable() -> Bool { device.isTorchAvailable }

    func forceOff() -> String? {
        do {
            try device.lockForConfiguration()
            if device.torchMode != .off { device.torchMode = .off }
            device.unlockForConfiguration()
            return nil
        } catch {
            return "\(error)"
        }
    }

    func finish() {
        if locked {
            device.unlockForConfiguration()
            locked = false
        }
    }
}
