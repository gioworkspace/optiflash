import Foundation

public enum OpticalState: String, Codable, Sendable {
    case on = "ON"
    case off = "OFF"
    case unknown = "UNKNOWN"
}

public enum ThresholdMode: Equatable, Codable, Sendable {
    /// Adaptive: thresholds from robust low/high percentiles of recent samples.
    case automatic
    /// Fixed normalized-luma threshold (0...1) with a small hysteresis band.
    case manual(level: Double)
}

public struct ClassifiedSample: Equatable, Sendable {
    public let time: Double
    public let signal: Double
    public let low: Double?
    public let high: Double?
    public let thresholdLow: Double?
    public let thresholdHigh: Double?
    /// (signal - low) / (high - low), nil until calibrated.
    public let normalized: Double?
    public let state: OpticalState
    /// 0...1 distance from the midpoint relative to half the span; 0 when unknown.
    public let confidence: Double
    public let reason: String?
}

/// ON/OFF/UNKNOWN classification with calibration from observed levels only.
/// It never sees the planned sequence. Samples between the hysteresis
/// thresholds, or with insufficient ON/OFF contrast, are UNKNOWN.
public final class LevelClassifier {
    public let mode: ThresholdMode
    public let windowSeconds: Double
    public let minimumContrast: Double
    public let hysteresisFraction: Double
    public let manualBand: Double

    private var times: [Double] = []
    private var values: [Double] = []
    private var head = 0
    private var cachedLow: Double?
    private var cachedHigh: Double?
    private var lastRecompute = -Double.infinity
    private let recomputeInterval = 1.0 / 30.0
    private let minimumSamples = 6

    public init(mode: ThresholdMode = .automatic, windowSeconds: Double, minimumContrast: Double = 0.04,
                hysteresisFraction: Double = 0.15, manualBand: Double = 0.02) {
        self.mode = mode
        self.windowSeconds = max(0.5, windowSeconds)
        self.minimumContrast = minimumContrast
        self.hysteresisFraction = hysteresisFraction
        self.manualBand = manualBand
    }

    /// Window long enough to contain ON and OFF levels during the longest
    /// planned run (16 symbols) at the configured rate.
    public static func recommendedWindow(symbolRate: Double) -> Double {
        max(2.0, 48.0 / max(symbolRate, 0.1))
    }

    public var calibratedLevels: (low: Double, high: Double)? {
        guard let low = cachedLow, let high = cachedHigh else { return nil }
        return (low, high)
    }

    public func classify(time: Double, signal: Double) -> ClassifiedSample {
        append(time: time, value: signal)
        if time - lastRecompute >= recomputeInterval || cachedLow == nil {
            recomputeLevels()
            lastRecompute = time
        }
        let low = cachedLow
        let high = cachedHigh
        switch mode {
        case .manual(let level):
            let lowerThreshold = level - manualBand
            let upperThreshold = level + manualBand
            let state: OpticalState = signal >= upperThreshold ? .on : (signal <= lowerThreshold ? .off : .unknown)
            var normalized: Double?
            if let low, let high, high - low > 0 { normalized = (signal - low) / (high - low) }
            let confidence = state == .unknown ? 0 : min(1, abs(signal - level) / max(manualBand * 4, 1e-6))
            return ClassifiedSample(time: time, signal: signal, low: low, high: high,
                                    thresholdLow: lowerThreshold, thresholdHigh: upperThreshold,
                                    normalized: normalized, state: state, confidence: confidence,
                                    reason: state == .unknown ? "between manual thresholds" : nil)
        case .automatic:
            guard let low, let high, values.count - head >= minimumSamples else {
                return ClassifiedSample(time: time, signal: signal, low: nil, high: nil, thresholdLow: nil,
                                        thresholdHigh: nil, normalized: nil, state: .unknown, confidence: 0,
                                        reason: "calibrating: too few samples")
            }
            let span = high - low
            guard span >= minimumContrast else {
                return ClassifiedSample(time: time, signal: signal, low: low, high: high, thresholdLow: nil,
                                        thresholdHigh: nil, normalized: nil, state: .unknown, confidence: 0,
                                        reason: "insufficient ON/OFF contrast")
            }
            let mid = low + span / 2
            let lowerThreshold = mid - hysteresisFraction * span
            let upperThreshold = mid + hysteresisFraction * span
            let state: OpticalState = signal >= upperThreshold ? .on : (signal <= lowerThreshold ? .off : .unknown)
            let confidence = state == .unknown ? 0 : min(1, abs(signal - mid) / (span / 2))
            return ClassifiedSample(time: time, signal: signal, low: low, high: high,
                                    thresholdLow: lowerThreshold, thresholdHigh: upperThreshold,
                                    normalized: (signal - low) / span, state: state, confidence: confidence,
                                    reason: state == .unknown ? "ambiguous level between thresholds" : nil)
        }
    }

    private func append(time: Double, value: Double) {
        times.append(time)
        values.append(value)
        while head < times.count && times[head] < time - windowSeconds { head += 1 }
        if head > 4096 {
            times.removeFirst(head)
            values.removeFirst(head)
            head = 0
        }
    }

    private func recomputeLevels() {
        let active = values[head...]
        guard active.count >= minimumSamples else { cachedLow = nil; cachedHigh = nil; return }
        let sorted = active.sorted()
        cachedLow = Stats.percentileSorted(sorted, 0.05)
        cachedHigh = Stats.percentileSorted(sorted, 0.95)
    }
}
