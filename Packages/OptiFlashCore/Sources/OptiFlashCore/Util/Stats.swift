import Foundation

public enum Stats {
    /// Linear-interpolated percentile of an ascending array, p in 0...1.
    public static func percentileSorted<C: RandomAccessCollection>(_ sorted: C, _ p: Double) -> Double?
    where C.Element == Double, C.Index == Int {
        guard !sorted.isEmpty else { return nil }
        if sorted.count == 1 { return sorted[sorted.startIndex] }
        let position = min(max(p, 0), 1) * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        let fraction = position - Double(lower)
        let a = sorted[sorted.startIndex + lower]
        let b = sorted[sorted.startIndex + upper]
        return a + (b - a) * fraction
    }

    public struct Summary: Equatable, Sendable {
        public let count: Int
        public let min: Double
        public let median: Double
        public let p95: Double
        public let max: Double
        public let mean: Double
        public let standardDeviation: Double
    }

    public static func summary(_ values: [Double]) -> Summary? {
        let finite = values.filter { $0.isFinite }
        guard !finite.isEmpty else { return nil }
        let sorted = finite.sorted()
        let mean = finite.reduce(0, +) / Double(finite.count)
        let variance = finite.count > 1
            ? finite.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(finite.count - 1) : 0
        return Summary(count: finite.count, min: sorted.first!, median: percentileSorted(sorted, 0.5)!,
                       p95: percentileSorted(sorted, 0.95)!, max: sorted.last!, mean: mean,
                       standardDeviation: variance.squareRoot())
    }
}
