import Foundation
@testable import OptiFlashCore

/// Deterministic RNG for synthetic test signals (tests only).
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func gaussian() -> Double {
        let u1 = max(Double.random(in: 0..<1, using: &self), 1e-12)
        let u2 = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

/// SYNTHETIC camera model used ONLY by unit tests. It never runs in the app and
/// its output is never presented as a measurement.
struct SyntheticCamera {
    var fps = 60.0
    var exposure = 1.0 / 1000.0
    var offLevel = 0.20
    var onLevel = 0.80
    var noise = 0.01
    var jitter = 0.0005
    var dropProbability = 0.0
    var clockDrift = 0.0          // transmitter symbol period scale error
    var txStart = 1.5             // seconds after first frame
    var listenAfterEnd = 2.0
    var blocked = false
    var seed: UInt64 = 7

    func frames(for symbols: [Bool], rate: Double) -> [FrameInput] {
        var rng = SplitMix64(seed: seed)
        let period = (1.0 / rate) * (1 + clockDrift)
        let total = txStart + Double(symbols.count) * period + listenAfterEnd
        var out: [FrameInput] = []
        var index = 0
        var t = 0.0
        func onFraction(_ a: Double, _ b: Double) -> Double {
            if blocked { return 0 }
            var covered = 0.0
            let first = max(0, Int(((a - txStart) / period).rounded(.down)))
            let last = min(symbols.count - 1, Int(((b - txStart) / period).rounded(.down)))
            if last < first || b <= txStart { return 0 }
            for i in first...last where symbols[i] {
                let s = txStart + Double(i) * period
                let e = s + period
                covered += max(0, min(b, e) - max(a, s))
            }
            return covered / max(b - a, 1e-9)
        }
        while t < total {
            let pts = t + Double.random(in: -jitter...jitter, using: &rng)
            if Double.random(in: 0..<1, using: &rng) >= dropProbability {
                let fraction = onFraction(pts, pts + exposure)
                var luma = offLevel + (onLevel - offLevel) * fraction + noise * rng.gaussian()
                luma = min(max(luma, 0), 1)
                let measurement = LumaMeasurement(roiLuma: luma, backgroundLuma: offLevel, clippedFraction: luma >= 0.98 ? 1 : 0,
                                                  roiPixelCount: 400, backgroundPixelCount: 400)
                out.append(FrameInput(frameIndex: index, ptsSeconds: 1000 + pts, arrivalNanoseconds: UInt64((1000 + pts) * 1e9),
                                      measurement: measurement, exposureSeconds: exposure, iso: 100))
            }
            index += 1
            t += 1.0 / fps
        }
        return out
    }
}

func runReceiver(configuration: TestConfiguration, transmitted: TestConfiguration? = nil, camera: SyntheticCamera,
                 threshold: ThresholdMode = .automatic) throws -> (ReceiverRecord, ReceiverVerification, ReferencePlan) {
    let txPlan = try ReferencePlan(configuration: transmitted ?? configuration)
    let rxPlan = try ReferencePlan(configuration: configuration)
    let pipeline = ReceiverPipeline(configuration: configuration, thresholdMode: threshold, expectedFrameInterval: 1 / camera.fps)
    for frame in camera.frames(for: txPlan.symbols, rate: Double((transmitted ?? configuration).symbolRate)) {
        pipeline.ingest(frame)
    }
    let record = pipeline.finish()
    return (record, BenchmarkVerifier.verifyReceiver(record: record, plan: rxPlan), rxPlan)
}

func metric(_ verification: ReceiverVerification, _ name: String) -> Metric? {
    verification.metrics.first { $0.name == name }
}
