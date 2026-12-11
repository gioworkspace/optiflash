import Foundation

/// Logical-bit to physical-symbol line codes. Symbol true = torch ON.
/// NRZ: 1 = ON, 0 = OFF. Manchester: 1 = ON,OFF ("10"); 0 = OFF,ON ("01").
public enum LineCode: String, Codable, CaseIterable, Sendable {
    case nrz = "NRZ"
    case manchester = "Manchester"

    public var symbolsPerBit: Int {
        switch self {
        case .nrz: return 1
        case .manchester: return 2
        }
    }

    public var displayName: String { rawValue }

    public func encode(_ bits: [Bool]) -> [Bool] {
        switch self {
        case .nrz:
            return bits
        case .manchester:
            var out = [Bool]()
            out.reserveCapacity(bits.count * 2)
            for bit in bits {
                out.append(bit)
                out.append(!bit)
            }
            return out
        }
    }

    /// Decodes observed symbols (nil = erasure / uncertain). A Manchester pair
    /// that is not "10" or "01" is an erasure, never guessed. A trailing odd
    /// Manchester symbol is ignored.
    public func decode(_ symbols: [Bool?]) -> [Bool?] {
        switch self {
        case .nrz:
            return symbols
        case .manchester:
            var out = [Bool?]()
            out.reserveCapacity(symbols.count / 2)
            var index = 0
            while index + 1 < symbols.count {
                if let first = symbols[index], let second = symbols[index + 1], first != second {
                    out.append(first)
                } else {
                    out.append(nil)
                }
                index += 2
            }
            return out
        }
    }
}
