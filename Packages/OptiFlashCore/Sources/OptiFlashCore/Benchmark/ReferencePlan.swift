import Foundation

/// Where a physical symbol sits in the planned schedule.
public enum ScheduleSegment: Equatable, Sendable {
    case acquisition
    case rawData(index: Int)
    case packetPreamble(packet: Int)
    case packetBody(packet: Int)
    case finalGuard

    public var label: String {
        switch self {
        case .acquisition: return "acquisition"
        case .rawData: return "raw_data"
        case .packetPreamble: return "packet_preamble"
        case .packetBody: return "packet_body"
        case .finalGuard: return "final_guard"
        }
    }
}

/// Complete planned optical schedule plus the reference data it encodes.
/// Used by the transmitter (to emit) and by the verifier (to compare after
/// decoding). It must never be handed to the decoder.
public struct ReferencePlan: Sendable {
    public let configuration: TestConfiguration
    public let symbols: [Bool]
    public let segments: [ScheduleSegment]
    public let symbolBudget: Int
    /// Raw patterns: the planned data symbols after the acquisition sync.
    public let rawDataSymbols: [Bool]
    /// PRBS raw pattern: the logical bits before line coding.
    public let rawDataBits: [Bool]
    /// Framed pattern: the planned frames, index == sequence.
    public let frames: [BenchmarkFrame]

    public var plannedPacketCount: Int { frames.count }
    public var scheduledDuration: Double { Double(symbols.count) / Double(configuration.symbolRate) }

    init(configuration: TestConfiguration, symbols: [Bool], segments: [ScheduleSegment], symbolBudget: Int,
         rawDataSymbols: [Bool], rawDataBits: [Bool], frames: [BenchmarkFrame]) {
        self.configuration = configuration
        self.symbols = symbols
        self.segments = segments
        self.symbolBudget = symbolBudget
        self.rawDataSymbols = rawDataSymbols
        self.rawDataBits = rawDataBits
        self.frames = frames
    }

    public init(configuration: TestConfiguration) throws {
        let issues = configuration.validate(role: .receiver)
        guard issues.isEmpty else {
            throw FitError.invalidConfiguration(issues.map(\.message).joined(separator: " "))
        }
        self.configuration = configuration
        var symbols = Wire.acquisition
        var segments = Array(repeating: ScheduleSegment.acquisition, count: symbols.count)
        var rawSymbols: [Bool] = []
        var rawBits: [Bool] = []
        var frames: [BenchmarkFrame] = []
        let rate = Double(configuration.symbolRate)
        let seconds = Double(configuration.durationSeconds)

        switch configuration.pattern {
        case .alternating, .longRuns, .prbs:
            let fit = try FitCalculator.raw(rate: rate, seconds: seconds, pattern: configuration.pattern,
                                            lineCode: configuration.lineCode)
            switch configuration.pattern {
            case .alternating:
                rawSymbols = Wire.alternating(fit.dataSymbols)
            case .longRuns:
                rawSymbols = (0..<fit.dataSymbols).map { ($0 / 16) % 2 == 0 }
            default:
                let bytes = XorShift32.bytes(seed: configuration.seed, count: fit.dataBits / 8) ?? []
                rawBits = Bits.msbFirst(bytes)
                rawSymbols = configuration.lineCode.encode(rawBits)
            }
            symbols += rawSymbols
            segments += (0..<rawSymbols.count).map { ScheduleSegment.rawData(index: $0) }
            symbolBudget = fit.symbolBudget
        case .framed:
            let fit = try FitCalculator.framed(rate: rate, seconds: seconds,
                                               payloadLength: configuration.payloadLength,
                                               lineCode: configuration.lineCode)
            guard fit.packetCount <= Int(UInt16.max) else {
                throw FitError.invalidConfiguration("too many packets")
            }
            var generator = XorShift32(seed: configuration.seed)!
            for sequence in 0..<fit.packetCount {
                let payload = (0..<configuration.payloadLength).map { _ in generator.nextByte() }
                let frame = try BenchmarkFrame(sessionTag: configuration.sessionTag, sequence: UInt16(sequence),
                                               totalPackets: UInt16(fit.packetCount), payload: payload)
                frames.append(frame)
                symbols += Wire.packetPreamble
                segments += Array(repeating: .packetPreamble(packet: sequence), count: Wire.packetPreambleSymbolCount)
                let body = configuration.lineCode.encode(Bits.msbFirst(frame.serialized()))
                symbols += body
                segments += Array(repeating: .packetBody(packet: sequence), count: body.count)
            }
            symbolBudget = fit.symbolBudget
        }
        symbols += Array(repeating: false, count: Wire.finalGuardSymbols)
        segments += Array(repeating: .finalGuard, count: Wire.finalGuardSymbols)
        self.symbols = symbols
        self.segments = segments
        self.rawDataSymbols = rawSymbols
        self.rawDataBits = rawBits
        self.frames = frames
    }
}
