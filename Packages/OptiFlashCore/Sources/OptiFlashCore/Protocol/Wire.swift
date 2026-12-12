import Foundation

/// Benchmark wire contract v1 constants (protocol/WIRE_PROTOCOL.md).
public enum Wire {
    public static let protocolVersion: UInt8 = 1
    public static let syncWord: UInt32 = 0xD391C5A7
    public static let syncSymbols: [Bool] = Bits.word32(syncWord)

    /// Physical alternating symbols, starting ON.
    public static func alternating(_ count: Int) -> [Bool] {
        (0..<count).map { $0 % 2 == 0 }
    }

    /// 8 OFF + 8 ON + 16 alternating + 32-symbol sync word = 64 symbols.
    public static let acquisition: [Bool] =
        Array(repeating: false, count: 8) + Array(repeating: true, count: 8) + alternating(16) + syncSymbols

    /// 16 alternating + 32-symbol sync word = 48 symbols before every framed packet.
    public static let packetPreamble: [Bool] = alternating(16) + syncSymbols

    /// Exactly 8 final OFF symbols reserved in every schedule.
    public static let finalGuardSymbols = 8

    /// Light-message whitening: every message frame byte (header, payload,
    /// CRC) is XORed with this fixed keystream so that long runs of 0x00/0xFF
    /// (header zeros, black or white image areas) still flash regularly and
    /// the receiver keeps its clock. Not encryption.
    public static let messageWhitening: [UInt8] = XorShift32.bytes(seed: 0x4F50_5446, count: 64) ?? []

    public static func whitenMessage(_ bytes: [UInt8]) -> [UInt8] {
        bytes.enumerated().map { $0.element ^ messageWhitening[$0.offset % messageWhitening.count] }
    }

    /// Whitening on decoded bits (erasures stay erasures).
    public static func whitenMessage(bits: [Bool?]) -> [Bool?] {
        bits.enumerated().map { index, bit in
            guard let bit else { return nil }
            let key = messageWhitening[(index / 8) % messageWhitening.count]
            let keyBit = (key >> UInt8(7 - index % 8)) & 1 == 1
            return bit != keyBit
        }
    }

    public static var acquisitionSymbolCount: Int { acquisition.count }
    public static var packetPreambleSymbolCount: Int { packetPreamble.count }
    /// Acquisition + final guard = 72 symbols of fixed per-trial overhead.
    public static var fixedTrialOverheadSymbols: Int { acquisitionSymbolCount + finalGuardSymbols }
}
