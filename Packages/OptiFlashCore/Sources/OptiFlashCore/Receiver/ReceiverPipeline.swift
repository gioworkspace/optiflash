import Foundation

public struct FrameInput: Sendable {
    public let frameIndex: Int
    /// Presentation timestamp, capture-session host clock, seconds.
    public let ptsSeconds: Double
    /// Callback arrival, process monotonic clock (separate time base), ns.
    public let arrivalNanoseconds: UInt64
    public let measurement: LumaMeasurement
    public let exposureSeconds: Double?
    public let iso: Double?

    public init(frameIndex: Int, ptsSeconds: Double, arrivalNanoseconds: UInt64, measurement: LumaMeasurement,
                exposureSeconds: Double?, iso: Double?) {
        self.frameIndex = frameIndex
        self.ptsSeconds = ptsSeconds
        self.arrivalNanoseconds = arrivalNanoseconds
        self.measurement = measurement
        self.exposureSeconds = exposureSeconds
        self.iso = iso
    }
}

public struct RawSignalRow: Sendable {
    public enum EventType: String, Sendable { case frame, drop }
    public let eventType: EventType
    public let frameIndex: Int?
    public let ptsSeconds: Double?
    public let arrivalNanoseconds: UInt64
    public let relativeSeconds: Double?
    public let frameIntervalMs: Double?
    public let roiLuma: Double?
    public let backgroundLuma: Double?
    public let normalizedLuma: Double?
    public let thresholdLow: Double?
    public let thresholdHigh: Double?
    public let state: OpticalState?
    public let confidence: Double?
    public let symbolIndex: Int?
    public let timingGap: Bool
    public let dropReason: String?
    public let exposureSeconds: Double?
    public let iso: Double?
}

public enum ReceiverStatus: String, Sendable {
    case idle = "Idle"
    case searching = "Searching"
    case calibrating = "Calibrating"
    case synchronized = "Synchronized"
    case decoding = "Decoding"
    case signalLost = "Signal lost"
    case finished = "Finished"
}

public struct TracePoint: Equatable, Sendable {
    public let time: Double
    public let value: Double
    public let state: OpticalState
}

public struct ReceiverSnapshot: Sendable {
    public var status: ReceiverStatus = .idle
    public var frames = 0
    public var drops = 0
    public var measuredFPS: Double?
    public var trace: [TracePoint] = []
    public var traceLow: Double?
    public var traceHigh: Double?
    public var latestState: OpticalState = .unknown
    public var acquired = false
    public var packetsValid = 0
    public var packetsCRCFailed = 0
    public var packetsErasure = 0
    public var packetsIncomplete = 0
    public var rawSymbolsDecided = 0
    public var rawSymbolsObserved = 0
    public var rawSymbolsPlanned = 0
    public var plannedPackets = 0
    public var listeningSeconds = 0.0
    public var clipped = false
    /// Message mode only: what has been reassembled so far.
    public var message: MessageAssembler?
    public init() {}
}

public struct RunningStats: Sendable {
    public private(set) var count = 0
    public private(set) var mean = 0.0
    private var m2 = 0.0
    public init() {}
    public mutating func add(_ value: Double) {
        count += 1
        let delta = value - mean
        mean += delta / Double(count)
        m2 += delta * (value - mean)
    }
    public var standardDeviation: Double? { count > 1 ? (m2 / Double(count - 1)).squareRoot() : nil }
}

/// Everything the receiver observed; input to verification and export.
public struct ReceiverRecord: Sendable {
    public let configuration: TestConfiguration?
    public let rows: [RawSignalRow]
    public let rowOverflow: Int
    public let decoderEvents: [DecoderEvent]
    public let firstPTS: Double?
    public let lastPTS: Double?
    public let frameCount: Int
    public let dropCount: Int
    public let frameIntervalsMs: [Double]
    public let timingGapCount: Int
    public let acquisitionTime: Double?
    public let estimatedTrialStart: Double?
    public let clockPeriodEstimate: Double?
    public let clockLockCount: Int
    public let signalLossCount: Int
    public let syncDetections: Int
    public let onStats: RunningStats
    public let offStats: RunningStats
    public let unknownSamples: Int
    public let finalLow: Double?
    public let finalHigh: Double?
    public let thresholdMode: ThresholdMode
}

/// Per-frame RX processing. Confined to the capture queue by the caller; does
/// cheap O(1)-amortised work per frame and keeps bounded buffers.
public final class ReceiverPipeline {
    public let configuration: TestConfiguration?
    public let thresholdMode: ThresholdMode
    public let expectedFrameInterval: Double?
    public let messageMode: Bool
    private var assembler = MessageAssembler()

    private let classifier: LevelClassifier
    private let clock: SymbolClock?
    private let decoder: StreamDecoder?
    private let maxRows: Int
    private let recording: Bool

    private var rows: [RawSignalRow] = []
    private var rowOverflow = 0
    private var events: [DecoderEvent] = []
    private var intervals: [Double] = []
    private var trace: [TracePoint] = []
    private let traceSeconds: Double
    private var firstPTS: Double?
    private var lastPTS: Double?
    private var frames = 0
    private var drops = 0
    private var gaps = 0
    private var locks = 0
    private var onStats = RunningStats()
    private var offStats = RunningStats()
    private var unknownSamples = 0
    private var acquisitionTime: Double?
    private var lostAfterAcquisition = false
    private var snapshotState = ReceiverSnapshot()

    /// - Parameter configuration: nil = monitor only (live trace, no decoding, no recording).
    /// - Parameter messageMode: receive light messages (rate and line code from
    ///   `configuration`); the raw signal is recorded for the diagnostic log.
    public init(configuration: TestConfiguration?, thresholdMode: ThresholdMode, expectedFrameInterval: Double?,
                maxRows: Int = 250_000, traceSeconds: Double = 3.0, messageMode: Bool = false) {
        self.messageMode = messageMode && configuration != nil
        self.configuration = configuration
        self.thresholdMode = thresholdMode
        self.expectedFrameInterval = expectedFrameInterval
        let rate = Double(configuration?.symbolRate ?? 10)
        let window = LevelClassifier.recommendedWindow(symbolRate: rate)
        classifier = LevelClassifier(mode: thresholdMode, windowSeconds: window,
                                     holdSeconds: (messageMode && configuration != nil) ? max(10, 3 * window) : nil)
        if let configuration, messageMode {
            clock = SymbolClock(nominalRate: Double(configuration.symbolRate), compensatesAsymmetry: true)
            decoder = StreamDecoder(configuration: .messages(lineCode: configuration.lineCode))
            snapshotState.message = MessageAssembler()
            // Recorded so a failed reception can be saved and diagnosed.
            recording = true
        } else if let configuration, let decoderConfiguration = DecoderConfiguration(configuration: configuration) {
            clock = SymbolClock(nominalRate: Double(configuration.symbolRate))
            decoder = StreamDecoder(configuration: decoderConfiguration)
            snapshotState.rawSymbolsPlanned = decoderConfiguration.plannedRawDataSymbols
            snapshotState.plannedPackets = decoderConfiguration.plannedPacketCount
            recording = true
        } else {
            clock = nil
            decoder = nil
            recording = false
        }
        self.maxRows = maxRows
        self.traceSeconds = traceSeconds
    }

    public func ingest(_ frame: FrameInput) {
        frames += 1
        let pts = frame.ptsSeconds
        var interval: Double?
        var gap = false
        if let last = lastPTS {
            let ms = (pts - last) * 1000
            interval = ms
            intervals.append(ms)
            if let expected = expectedFrameInterval, ms > expected * 1000 * 1.5 {
                gap = true
                gaps += 1
            }
        }
        if firstPTS == nil { firstPTS = pts }
        lastPTS = pts
        let sampleTime = pts + (frame.exposureSeconds ?? 0) / 2
        let classified = classifier.classify(time: sampleTime, signal: frame.measurement.roiLuma)
        switch classified.state {
        case .on: onStats.add(classified.signal)
        case .off: offStats.add(classified.signal)
        case .unknown: unknownSamples += 1
        }
        if let clock, let decoder {
            for clockEvent in clock.push(time: sampleTime, state: classified.state) {
                if case .locked = clockEvent { locks += 1 }
                for decoderEvent in decoder.push(clockEvent) {
                    record(decoderEvent)
                }
            }
        }
        appendTrace(TracePoint(time: pts, value: classified.signal, state: classified.state))
        if recording {
            appendRow(RawSignalRow(eventType: .frame, frameIndex: frame.frameIndex, ptsSeconds: pts,
                                   arrivalNanoseconds: frame.arrivalNanoseconds,
                                   relativeSeconds: pts - (firstPTS ?? pts), frameIntervalMs: interval,
                                   roiLuma: frame.measurement.roiLuma, backgroundLuma: frame.measurement.backgroundLuma,
                                   normalizedLuma: classified.normalized, thresholdLow: classified.thresholdLow,
                                   thresholdHigh: classified.thresholdHigh, state: classified.state,
                                   confidence: classified.confidence, symbolIndex: clock?.estimatedSlot(at: sampleTime),
                                   timingGap: gap, dropReason: nil, exposureSeconds: frame.exposureSeconds,
                                   iso: frame.iso))
        }
        updateSnapshot(classified: classified, clipped: frame.measurement.clippedFraction > 0.5)
    }

    public func noteDrop(ptsSeconds: Double?, arrivalNanoseconds: UInt64, reason: String) {
        drops += 1
        snapshotState.drops = drops
        guard recording else { return }
        appendRow(RawSignalRow(eventType: .drop, frameIndex: nil, ptsSeconds: ptsSeconds,
                               arrivalNanoseconds: arrivalNanoseconds,
                               relativeSeconds: ptsSeconds.map { $0 - (firstPTS ?? $0) }, frameIntervalMs: nil,
                               roiLuma: nil, backgroundLuma: nil, normalizedLuma: nil, thresholdLow: nil,
                               thresholdHigh: nil, state: nil, confidence: nil, symbolIndex: nil, timingGap: true,
                               dropReason: reason, exposureSeconds: nil, iso: nil))
    }

    /// Copy for the UI (read at ~10 Hz by the caller, never per frame).
    public var snapshot: ReceiverSnapshot {
        var copy = snapshotState
        let cutoff = (lastPTS ?? 0) - traceSeconds
        copy.trace = trace.filter { $0.time >= cutoff }
        return copy
    }

    /// Planned trial start estimated from the acquisition sync (sample time base).
    public var estimatedTrialStart: Double? {
        guard let acquisitionTime, let configuration else { return nil }
        // acquisitionTime is the start of the last sync symbol (index 63 of the acquisition).
        return acquisitionTime - Double(Wire.acquisitionSymbolCount - 1) / Double(configuration.symbolRate)
    }

    /// Non-nil once the receive session should end on its own.
    public func completionReason() -> String? {
        guard let configuration, let first = firstPTS, let last = lastPTS else { return nil }
        if messageMode {
            if assembler.isComplete { return "message received" }
            if let lastPacket = assembler.lastPacketTime, last - lastPacket > Self.messageIdleTimeout {
                return "timeout: message incomplete"
            }
            if acquisitionTime == nil, last - first > Self.messageListenTimeout { return "timeout: no signal" }
            return nil
        }
        if let start = estimatedTrialStart {
            if last >= start + Double(configuration.durationSeconds) + 1.0 {
                return "planned trial window elapsed"
            }
        } else if last - first > Double(configuration.durationSeconds) + 60 {
            return "timeout: no acquisition"
        }
        return nil
    }

    public static let messageIdleTimeout = 90.0
    public static let messageListenTimeout = 600.0

    public func finish() -> ReceiverRecord {
        snapshotState.status = .finished
        return ReceiverRecord(configuration: configuration, rows: rows, rowOverflow: rowOverflow, decoderEvents: events,
                              firstPTS: firstPTS, lastPTS: lastPTS, frameCount: frames, dropCount: drops,
                              frameIntervalsMs: intervals, timingGapCount: gaps, acquisitionTime: acquisitionTime,
                              estimatedTrialStart: estimatedTrialStart, clockPeriodEstimate: clock?.period,
                              clockLockCount: locks, signalLossCount: decoder?.lossCount ?? 0,
                              syncDetections: decoder?.syncDetections ?? 0, onStats: onStats, offStats: offStats,
                              unknownSamples: unknownSamples, finalLow: classifier.calibratedLevels?.low,
                              finalHigh: classifier.calibratedLevels?.high, thresholdMode: thresholdMode)
    }

    private func record(_ event: DecoderEvent) {
        if events.count < maxRows { events.append(event) }
        switch event {
        case .acquisition(let time):
            acquisitionTime = time
            snapshotState.acquired = true
            lostAfterAcquisition = false
        case .rawSymbol(_, let value, _):
            snapshotState.rawSymbolsObserved += 1
            if value != nil { snapshotState.rawSymbolsDecided += 1 }
        case .packet(let packet):
            if messageMode, assembler.add(packet) { snapshotState.message = assembler }
            switch packet.status {
            case .valid: snapshotState.packetsValid += 1
            case .crcFailed: snapshotState.packetsCRCFailed += 1
            case .erasure: snapshotState.packetsErasure += 1
            case .incomplete: snapshotState.packetsIncomplete += 1
            }
        case .signalLost:
            if acquisitionTime != nil { lostAfterAcquisition = true }
        case .rawComplete, .candidateRejected:
            break
        }
        if case .packet = event { lostAfterAcquisition = false }
    }

    private func appendRow(_ row: RawSignalRow) {
        if rows.count < maxRows { rows.append(row) } else { rowOverflow += 1 }
    }

    private func appendTrace(_ point: TracePoint) {
        trace.append(point)
        let cutoff = point.time - traceSeconds
        if let first = trace.first, first.time < cutoff - 1.0 {
            trace.removeAll { $0.time < cutoff }
        }
    }

    private func updateSnapshot(classified: ClassifiedSample, clipped: Bool) {
        snapshotState.frames = frames
        snapshotState.latestState = classified.state
        snapshotState.clipped = clipped
        if let first = firstPTS, let last = lastPTS {
            snapshotState.listeningSeconds = last - first
            if frames > 1 && last > first { snapshotState.measuredFPS = Double(frames - 1) / (last - first) }
        }
        snapshotState.traceLow = classified.low
        snapshotState.traceHigh = classified.high
        let calibrated = classified.reason != "insufficient ON/OFF contrast" && classified.low != nil
        if decoder == nil {
            snapshotState.status = calibrated ? .calibrating : .searching
            return
        }
        if !snapshotState.acquired {
            snapshotState.status = calibrated ? .calibrating : .searching
        } else if lostAfterAcquisition {
            snapshotState.status = .signalLost
        } else if let decoder, decoder.phase == .readingFrame || decoder.phase == .rawCapture {
            snapshotState.status = .decoding
        } else {
            snapshotState.status = .synchronized
        }
    }
}
