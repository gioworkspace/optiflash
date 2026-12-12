import Foundation

/// Structural knowledge the receiver is allowed to have (matched manually):
/// pattern kind, line code, session tag, planned counts. Never the payload.
public struct DecoderConfiguration: Equatable, Sendable {
    public let pattern: TestPattern
    public let lineCode: LineCode
    public let sessionTag: UInt16
    public let plannedPacketCount: Int
    public let plannedRawDataSymbols: Int
    /// Text-message mode: accepts message frames (type 2) with any message ID
    /// and packet count; benchmark frames are rejected.
    public let acceptsMessages: Bool

    public init(pattern: TestPattern, lineCode: LineCode, sessionTag: UInt16,
                plannedPacketCount: Int, plannedRawDataSymbols: Int, acceptsMessages: Bool = false) {
        self.acceptsMessages = acceptsMessages
        self.pattern = pattern
        self.lineCode = lineCode
        self.sessionTag = sessionTag
        self.plannedPacketCount = plannedPacketCount
        self.plannedRawDataSymbols = plannedRawDataSymbols
    }

    /// Message receiver: only the line code is known in advance.
    public static func messages(lineCode: LineCode) -> DecoderConfiguration {
        DecoderConfiguration(pattern: .framed, lineCode: lineCode, sessionTag: 0, plannedPacketCount: 0,
                             plannedRawDataSymbols: 0, acceptsMessages: true)
    }

    /// Derives decoder knowledge from a configuration. Uses only fit counts and
    /// the tag; the seed is not consulted.
    public init?(configuration: TestConfiguration) {
        switch configuration.pattern {
        case .framed:
            guard let fit = configuration.framedFit() else { return nil }
            self.init(pattern: .framed, lineCode: configuration.lineCode, sessionTag: configuration.sessionTag,
                      plannedPacketCount: fit.packetCount, plannedRawDataSymbols: 0)
        default:
            guard let fit = configuration.rawFit() else { return nil }
            self.init(pattern: configuration.pattern, lineCode: configuration.lineCode,
                      sessionTag: configuration.sessionTag, plannedPacketCount: 0,
                      plannedRawDataSymbols: fit.dataSymbols)
        }
    }
}

public enum PacketStatus: String, Codable, Sendable {
    case valid = "crc_valid"
    case crcFailed = "crc_failed"
    case erasure = "erasure"
    case incomplete = "incomplete"
}

/// One observed packet candidate, decoded without any reference payload.
public struct PacketObservation: Equatable, Sendable {
    public let status: PacketStatus
    public let sequence: Int
    public let totalPackets: Int
    public let payloadLength: Int
    /// Payload bits as decoded (nil = erasure). Present for every status except incomplete.
    public let payloadBits: [Bool?]
    /// Payload bytes, only when every bit was decided.
    public let payload: [UInt8]?
    public let time: Double
    public let error: String?
    /// Header fields as read (message mode uses the tag as the message ID).
    public var frameType: UInt8 = BenchmarkFrame.benchmarkType
    public var sessionTag: UInt16 = 0
}

public enum DecoderEvent: Equatable, Sendable {
    case acquisition(time: Double)
    case rawSymbol(index: Int, value: Bool?, time: Double)
    case rawComplete(time: Double)
    case packet(PacketObservation)
    case candidateRejected(time: Double, reason: String)
    case signalLost(time: Double, reason: String)
}

public enum DecoderPhase: String, Sendable {
    case searching
    case readingFrame
    case rawCapture
    case rawDone
    case rawLost
}

/// Searches the 32-symbol sync word only while searching; once a candidate
/// header validates, the whole frame is consumed before searching resumes, so
/// sync-like bit patterns inside a payload are never accepted as markers. A
/// header that fails validation backtracks to one symbol after the candidate.
public final class StreamDecoder {
    public let configuration: DecoderConfiguration
    public private(set) var phase: DecoderPhase = .searching
    public private(set) var acquired = false
    public private(set) var syncDetections = 0
    public private(set) var lossCount = 0

    private var buffer: [RecoveredSymbol] = []
    private var base = 0
    private var scanFrom = 0
    private var candidateStart = 0
    private var syncEnd = 0
    private var rawNext = 0
    private let syncPattern = Wire.syncSymbols

    public init(configuration: DecoderConfiguration) {
        self.configuration = configuration
    }

    public func push(_ event: ClockEvent) -> [DecoderEvent] {
        switch event {
        case .locked:
            return []
        case .signalLost(let time, let reason):
            return handleLoss(time: time, reason: reason)
        case .symbol(let symbol):
            buffer.append(symbol)
            return process()
        }
    }

    private var end: Int { base + buffer.count }
    private func symbol(at absolute: Int) -> RecoveredSymbol { buffer[absolute - base] }

    private func handleLoss(time: Double, reason: String) -> [DecoderEvent] {
        var events: [DecoderEvent] = []
        lossCount += 1
        switch phase {
        case .readingFrame:
            events.append(.packet(PacketObservation(status: .incomplete, sequence: -1, totalPackets: -1,
                                                    payloadLength: 0, payloadBits: [], payload: nil,
                                                    time: time, error: "signal lost during frame: \(reason)")))
            phase = .searching
        case .rawCapture:
            phase = .rawLost
        default:
            break
        }
        events.append(.signalLost(time: time, reason: reason))
        // Symbols across a loss are not contiguous: restart buffering.
        base = end
        buffer.removeAll(keepingCapacity: true)
        scanFrom = base
        return events
    }

    private func process() -> [DecoderEvent] {
        var events: [DecoderEvent] = []
        var progressed = true
        while progressed {
            progressed = false
            switch phase {
            case .searching:
                while scanFrom + syncPattern.count <= end {
                    if matchesSync(at: scanFrom) {
                        candidateStart = scanFrom
                        syncEnd = scanFrom + syncPattern.count
                        let time = symbol(at: syncEnd - 1).slotStart
                        if !acquired {
                            acquired = true
                            events.append(.acquisition(time: time))
                        }
                        syncDetections += 1
                        if configuration.pattern.isRaw {
                            if rawNext == 0 && phase == .searching {
                                phase = .rawCapture
                                rawNext = syncEnd
                            }
                        } else {
                            phase = .readingFrame
                        }
                        progressed = true
                        break
                    }
                    scanFrom += 1
                }
            case .readingFrame:
                let result = readFrame()
                events += result.events
                progressed = result.progressed
            case .rawCapture:
                while rawNext < end {
                    let index = rawNext - syncEnd
                    if index >= configuration.plannedRawDataSymbols {
                        phase = .rawDone
                        events.append(.rawComplete(time: symbol(at: rawNext).slotStart))
                        break
                    }
                    let s = symbol(at: rawNext)
                    events.append(.rawSymbol(index: index, value: s.value, time: s.slotStart))
                    rawNext += 1
                }
                if phase == .rawCapture && rawNext - syncEnd >= configuration.plannedRawDataSymbols {
                    phase = .rawDone
                    events.append(.rawComplete(time: buffer.last?.slotStart ?? 0))
                }
            case .rawDone, .rawLost:
                break
            }
        }
        trim()
        return events
    }

    private func matchesSync(at start: Int) -> Bool {
        for offset in 0..<syncPattern.count {
            guard let value = symbol(at: start + offset).value, value == syncPattern[offset] else { return false }
        }
        return true
    }

    private func decodeBits(from start: Int, symbolCount: Int) -> [Bool?] {
        let symbols = (start..<(start + symbolCount)).map { symbol(at: $0).value }
        return configuration.lineCode.decode(symbols)
    }

    /// Frame bits after the sync word; message frames are de-whitened.
    private func frameBits(from start: Int, symbolCount: Int) -> [Bool?] {
        let bits = decodeBits(from: start, symbolCount: symbolCount)
        return configuration.acceptsMessages ? Wire.whitenMessage(bits: bits) : bits
    }

    private func rejectCandidate(reason: String, time: Double) -> [DecoderEvent] {
        phase = .searching
        scanFrom = candidateStart + 1
        return [.candidateRejected(time: time, reason: reason)]
    }

    private func readFrame() -> (events: [DecoderEvent], progressed: Bool) {
        let perBit = configuration.lineCode.symbolsPerBit
        let headerSymbols = BenchmarkFrame.headerLength * 8 * perBit
        guard end >= syncEnd + headerSymbols else { return ([], false) }
        let time = symbol(at: syncEnd).slotStart
        let headerBits = frameBits(from: syncEnd, symbolCount: headerSymbols)
        guard headerBits.allSatisfy({ $0 != nil }), let headerBytes = Bits.bytes(fromMSBFirst: headerBits.map { $0! }) else {
            return (rejectCandidate(reason: "erasure in header", time: time), true)
        }
        let header: BenchmarkFrame.Header
        do {
            header = try BenchmarkFrame.parseHeader(headerBytes)
        } catch {
            return (rejectCandidate(reason: "invalid header: \(error)", time: time), true)
        }
        if configuration.acceptsMessages {
            guard header.type == BenchmarkFrame.messageType else {
                return (rejectCandidate(reason: "frame type \(header.type) is not a message", time: time), true)
            }
            guard Int(header.totalPackets) <= OpticalContent.maxPackets else {
                return (rejectCandidate(reason: "message claims \(header.totalPackets) packets (max \(OpticalContent.maxPackets))", time: time), true)
            }
        } else {
            guard header.type == BenchmarkFrame.benchmarkType else {
                return (rejectCandidate(reason: "frame type \(header.type) is not a benchmark frame", time: time), true)
            }
            guard header.sessionTag == configuration.sessionTag else {
                return (rejectCandidate(reason: String(format: "session tag %04X does not match %04X", header.sessionTag, configuration.sessionTag), time: time), true)
            }
            guard Int(header.totalPackets) == configuration.plannedPacketCount else {
                return (rejectCandidate(reason: "total packets \(header.totalPackets) does not match planned \(configuration.plannedPacketCount)", time: time), true)
            }
        }
        let frameBytes = BenchmarkFrame.overheadBytes + header.payloadLength
        let frameSymbols = frameBytes * 8 * perBit
        guard end >= syncEnd + frameSymbols else { return ([], false) }
        let bits = frameBits(from: syncEnd, symbolCount: frameSymbols)
        let payloadRange = (BenchmarkFrame.headerLength * 8)..<((BenchmarkFrame.headerLength + header.payloadLength) * 8)
        let payloadBits = Array(bits[payloadRange])
        let status: PacketStatus
        var payload: [UInt8]?
        var errorText: String?
        if bits.contains(where: { $0 == nil }) {
            status = .erasure
            errorText = "\(bits.filter { $0 == nil }.count) erased bits"
        } else if let bytes = Bits.bytes(fromMSBFirst: bits.map { $0! }) {
            do {
                let frame = try BenchmarkFrame.parse(bytes)
                status = .valid
                payload = frame.payload
            } catch {
                status = .crcFailed
                errorText = "\(error)"
                payload = Array(bytes[BenchmarkFrame.headerLength..<(BenchmarkFrame.headerLength + header.payloadLength)])
            }
        } else {
            status = .erasure
            errorText = "bit packing failed"
        }
        let observation = PacketObservation(status: status, sequence: Int(header.sequence),
                                            totalPackets: Int(header.totalPackets),
                                            payloadLength: header.payloadLength, payloadBits: payloadBits,
                                            payload: payload, time: time, error: errorText,
                                            frameType: header.type, sessionTag: header.sessionTag)
        phase = .searching
        scanFrom = syncEnd + frameSymbols
        return ([.packet(observation)], true)
    }

    private func trim() {
        var keepFrom: Int
        switch phase {
        case .searching: keepFrom = scanFrom
        case .readingFrame: keepFrom = candidateStart
        case .rawCapture: keepFrom = rawNext
        case .rawDone, .rawLost: keepFrom = end
        }
        keepFrom = min(keepFrom, end)
        let drop = keepFrom - base
        if drop > 1024 || (drop > 0 && drop == buffer.count) {
            buffer.removeFirst(drop)
            base = keepFrom
        }
    }
}
