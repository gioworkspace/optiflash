import Foundation

public struct FramedFit: Equatable, Sendable {
    public let packetCount: Int
    public let payloadBytes: Int
    public let symbolBudget: Int
    public let symbolsPerPacket: Int
    public let scheduledSymbols: Int
    /// Theoretical, zero-error payload bits / configured duration. NOT a measurement.
    public let nominalGoodputBitsPerSecond: Double
    public var fits: Bool { packetCount > 0 }
}

public struct RawFit: Equatable, Sendable {
    public let symbolBudget: Int
    public let dataSymbols: Int
    /// Logical bits carried by dataSymbols (PRBS only; equals dataSymbols for NRZ).
    public let dataBits: Int
    public let scheduledSymbols: Int
    public var fits: Bool { dataSymbols > 0 }
}

public enum FitError: Error, Equatable, CustomStringConvertible {
    case invalidConfiguration(String)
    public var description: String {
        switch self { case .invalidConfiguration(let why): return why }
    }
}

/// Exact duration-fit calculator. Mirrors `fit()` in reference_codec.py:
/// 64 acquisition + 8 final OFF symbols, 48 preamble symbols per packet,
/// 11 bytes of header+CRC per packet. Only complete packets are scheduled.
public enum FitCalculator {
    public static func symbolBudget(rate: Double, seconds: Double) -> Int {
        Int((rate * seconds).rounded(.down))
    }

    public static func framed(rate: Double, seconds: Double, payloadLength: Int, lineCode: LineCode) throws -> FramedFit {
        guard rate > 0, seconds > 0, (1...BenchmarkFrame.maxPayloadLength).contains(payloadLength) else {
            throw FitError.invalidConfiguration("rate, duration and payload length 1...32 are required")
        }
        let budget = symbolBudget(rate: rate, seconds: seconds)
        let perPacket = Wire.packetPreambleSymbolCount + 8 * (BenchmarkFrame.overheadBytes + payloadLength) * lineCode.symbolsPerBit
        let count = max(0, (budget - Wire.fixedTrialOverheadSymbols) / perPacket)
        return FramedFit(packetCount: count,
                         payloadBytes: count * payloadLength,
                         symbolBudget: budget,
                         symbolsPerPacket: perPacket,
                         scheduledSymbols: Wire.fixedTrialOverheadSymbols + count * perPacket,
                         nominalGoodputBitsPerSecond: Double(count * payloadLength * 8) / seconds)
    }

    /// Raw patterns: calibration + sync, data, final guard. PRBS data is rounded
    /// down to whole bytes (explicit byte boundary) of line-coded bits.
    public static func raw(rate: Double, seconds: Double, pattern: TestPattern, lineCode: LineCode) throws -> RawFit {
        guard rate > 0, seconds > 0, pattern.isRaw else {
            throw FitError.invalidConfiguration("raw fit needs a raw pattern, positive rate and duration")
        }
        let budget = symbolBudget(rate: rate, seconds: seconds)
        let available = max(0, budget - Wire.fixedTrialOverheadSymbols)
        let dataSymbols: Int
        let dataBits: Int
        switch pattern {
        case .alternating, .longRuns:
            dataSymbols = available
            dataBits = available
        case .prbs:
            let bytes = available / (8 * lineCode.symbolsPerBit)
            dataBits = bytes * 8
            dataSymbols = dataBits * lineCode.symbolsPerBit
        case .framed:
            dataSymbols = 0
            dataBits = 0
        }
        return RawFit(symbolBudget: budget, dataSymbols: dataSymbols, dataBits: dataBits,
                      scheduledSymbols: Wire.fixedTrialOverheadSymbols + dataSymbols)
    }
}
