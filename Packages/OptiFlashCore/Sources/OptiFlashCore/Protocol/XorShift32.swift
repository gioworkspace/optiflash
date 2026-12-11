import Foundation

/// Reference generator from WIRE_PROTOCOL.md: xorshift32 (13, 17, 5), nonzero
/// seed, outputs the low byte after each state update. Used ONLY by the
/// transmitter schedule and the benchmark verifier, never by the decoder.
public struct XorShift32 {
    public private(set) var state: UInt32

    public init?(seed: UInt32) {
        guard seed != 0 else { return nil }
        state = seed
    }

    public mutating func nextByte() -> UInt8 {
        var x = state
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        state = x
        return UInt8(truncatingIfNeeded: x)
    }

    public static func bytes(seed: UInt32, count: Int) -> [UInt8]? {
        guard count >= 0, var generator = XorShift32(seed: seed) else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(count)
        for _ in 0..<count { out.append(generator.nextByte()) }
        return out
    }
}
