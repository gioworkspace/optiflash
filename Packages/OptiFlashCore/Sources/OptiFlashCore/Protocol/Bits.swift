import Foundation

/// Bit helpers. All packing is MSB-first, no padding.
public enum Bits {
    public static func msbFirst(_ bytes: [UInt8]) -> [Bool] {
        var out = [Bool]()
        out.reserveCapacity(bytes.count * 8)
        for byte in bytes {
            for shift in stride(from: 7, through: 0, by: -1) {
                out.append((byte >> UInt8(shift)) & 1 == 1)
            }
        }
        return out
    }

    /// Returns nil unless the bit count is a whole number of bytes.
    public static func bytes(fromMSBFirst bits: [Bool]) -> [UInt8]? {
        guard bits.count % 8 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(bits.count / 8)
        var index = 0
        while index < bits.count {
            var value: UInt8 = 0
            for offset in 0..<8 {
                value = (value << 1) | (bits[index + offset] ? 1 : 0)
            }
            out.append(value)
            index += 8
        }
        return out
    }

    public static func word32(_ word: UInt32) -> [Bool] {
        (0..<32).map { (word >> UInt32(31 - $0)) & 1 == 1 }
    }

    public static func string(_ bits: [Bool]) -> String {
        String(bits.map { $0 ? "1" : "0" })
    }

    public static func parse(_ text: String) -> [Bool] {
        text.compactMap { character -> Bool? in
            switch character {
            case "1": return true
            case "0": return false
            default: return nil
            }
        }
    }
}
