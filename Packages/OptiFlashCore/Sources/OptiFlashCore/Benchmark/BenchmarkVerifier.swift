import Foundation

public struct DecodedBitRow: Sendable {
    public let bitIndex: Int
    public let relativeSeconds: Double?
    public let physicalSymbols: String
    public let decodedBit: Bool?
    public let classification: String
    public let referenceIndex: Int?
    public let referenceBit: Bool?
    public let comparison: String
}

public struct PacketResultRow: Sendable {
    public let sequence: Int?
    public let expectedCount: Int
    public let arrivalSeconds: Double?
    public let payloadLength: Int?
    public let crcValid: Bool?
    public let referenceMatch: Bool?
    public let duplicate: Bool?
    public let status: String
    public let error: String?
}

/// One line of the on-screen result panel. Values are formatted from metrics.
public struct ResultLine: Equatable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let value: String
    public init(label: String, value: String) { self.label = label; self.value = value }
}

public struct ReceiverVerification: Sendable {
    public let metrics: [Metric]
    public let decodedBits: [DecodedBitRow]
    public let packets: [PacketResultRow]
    public let lines: [ResultLine]
}

public struct TransmitterSummary: Sendable {
    public let metrics: [Metric]
    public let lines: [ResultLine]
}

/// Compares independently decoded events with the reference plan. Runs only
/// after decoding; the decoder never receives the reference.
public enum BenchmarkVerifier {
    public static func verifyReceiver(record: ReceiverRecord, plan: ReferencePlan) -> ReceiverVerification {
        var metrics = receiverCommonMetrics(record: record, plan: plan)
        var lines = receiverCommonLines(record: record)
        var bitRows: [DecodedBitRow] = []
        var packetRows: [PacketResultRow] = []
        let origin = record.estimatedTrialStart
        func relative(_ time: Double) -> Double? { origin.map { time - $0 } }
        let acquired = record.acquisitionTime != nil

        if plan.configuration.pattern.isRaw {
            var observed: [Int: (value: Bool?, time: Double)] = [:]
            for event in record.decoderEvents {
                if case .rawSymbol(let index, let value, let time) = event { observed[index] = (value, time) }
            }
            let planned = plan.rawDataSymbols
            var correct = 0, substitutions = 0, erasures = 0, missing = 0
            var observedTransitions = 0, plannedTransitions = 0
            var previousObserved: Bool?
            for (index, reference) in planned.enumerated() {
                if index > 0 && planned[index - 1] != reference { plannedTransitions += 1 }
                guard let entry = observed[index] else {
                    missing += 1
                    previousObserved = nil
                    if plan.configuration.pattern != .prbs {
                        bitRows.append(DecodedBitRow(bitIndex: index, relativeSeconds: nil, physicalSymbols: "",
                                                     decodedBit: nil, classification: "missing", referenceIndex: index,
                                                     referenceBit: reference, comparison: "erasure"))
                    }
                    continue
                }
                if let value = entry.value {
                    if let previousObserved, previousObserved != value { observedTransitions += 1 }
                    previousObserved = value
                    if value == reference { correct += 1 } else { substitutions += 1 }
                } else {
                    erasures += 1
                    previousObserved = nil
                }
                if plan.configuration.pattern != .prbs {
                    bitRows.append(DecodedBitRow(bitIndex: index, relativeSeconds: relative(entry.time),
                                                 physicalSymbols: entry.value.map { $0 ? "1" : "0" } ?? "?",
                                                 decodedBit: entry.value,
                                                 classification: entry.value == nil ? "uncertain" : "decided",
                                                 referenceIndex: index, referenceBit: reference,
                                                 comparison: entry.value == nil ? "erasure" : (entry.value == reference ? "match" : "substitution")))
                }
            }
            let noAlign = acquired ? nil : "no acquisition sync observed; symbols cannot be aligned"
            metrics.append(Metric.count("planned_data_symbols", planned.count, method: "fit calculator"))
            metrics.append(Metric.count("observed_data_symbols", observed.count, method: "symbols decoded after acquisition sync, indexed from sync end"))
            if acquired {
                metrics.append(Metric.ratio("symbol_substitution_rate", numerator: substitutions, denominator: correct + substitutions,
                                            method: "substitutions / decided physical symbols aligned by index from the sync word"))
            } else {
                metrics.append(Metric.unavailable("symbol_substitution_rate", units: "ratio", reason: noAlign!))
            }
            metrics.append(Metric.ratio("symbol_erasure_rate", numerator: erasures + missing, denominator: planned.count,
                                        method: "(uncertain + never observed) / planned data symbols"))
            metrics.append(Metric.count("symbol_substitutions", substitutions, method: "decided symbol differs from reference"))
            metrics.append(Metric.count("symbol_erasures_uncertain", erasures, method: "slot decided as uncertain"))
            metrics.append(Metric.count("symbol_erasures_not_observed", missing, method: "planned index never observed (no sync, loss or end)"))
            metrics.append(Metric.unavailable("insertions_deletions", units: "count",
                                              reason: "raw symbols are aligned by index from the sync word; a slip shows up as substitutions, not as a separate insertion count"))
            metrics.append(Metric.count("planned_transitions", plannedTransitions, method: "reference transitions within data"))
            metrics.append(Metric.count("observed_transitions_between_decided_neighbours", observedTransitions,
                                        method: "transitions between consecutive decided observed symbols"))
            if let period = record.clockPeriodEstimate {
                metrics.append(Metric("observed_symbol_rate", units: "symbols/s", value: 1 / period,
                                      method: "receiver clock-recovery period estimate (bounded ±3% around nominal)"))
            }
            lines.append(ResultLine(label: "Symbol substitutions", value: acquired ? "\(substitutions) / \(correct + substitutions)" : "Not aligned"))
            lines.append(ResultLine(label: "Erasures", value: "\(erasures + missing) / \(planned.count)"))

            if plan.configuration.pattern == .prbs {
                let lineCode = plan.configuration.lineCode
                let perBit = lineCode.symbolsPerBit
                var bitCorrect = 0, bitSubs = 0, bitErasures = 0
                for (bitIndex, reference) in plan.rawDataBits.enumerated() {
                    let symbolIndices = (bitIndex * perBit)..<((bitIndex + 1) * perBit)
                    let symbols = symbolIndices.map { observed[$0]?.value }
                    let observedAny = symbolIndices.contains { observed[$0] != nil }
                    let decoded = lineCode.decode(symbols).first ?? nil
                    let time = observed[symbolIndices.lowerBound]?.time
                    let physical = symbols.map { $0.map { $0 ? "1" : "0" } ?? "?" }.joined()
                    let comparison: String
                    if let decoded {
                        if decoded == reference { bitCorrect += 1; comparison = "match" } else { bitSubs += 1; comparison = "substitution" }
                    } else {
                        bitErasures += 1
                        comparison = "erasure"
                    }
                    bitRows.append(DecodedBitRow(bitIndex: bitIndex, relativeSeconds: time.flatMap(relative),
                                                 physicalSymbols: observedAny ? physical : "",
                                                 decodedBit: decoded,
                                                 classification: observedAny ? (decoded == nil ? "uncertain" : "decided") : "missing",
                                                 referenceIndex: bitIndex, referenceBit: reference, comparison: comparison))
                }
                if acquired {
                    metrics.append(Metric.ratio("substitution_ber", numerator: bitSubs, denominator: bitCorrect + bitSubs,
                                                method: "substitutions / aligned reference-comparable decoded bits (\(lineCode.rawValue))"))
                } else {
                    metrics.append(Metric.unavailable("substitution_ber", units: "ratio", reason: noAlign!))
                }
                metrics.append(Metric.ratio("bit_erasure_rate", numerator: bitErasures, denominator: plan.rawDataBits.count,
                                            method: "erased or unobserved bits / planned bits"))
                metrics.append(zeroErrorBound(errors: bitSubs, comparable: bitCorrect + bitSubs))
                lines.append(ResultLine(label: "Bit errors (BER)", value: acquired ? "\(bitSubs) / \(bitCorrect + bitSubs)" : "Not aligned"))
            }
            metrics.append(Metric.unavailable("packet_error_rate", units: "ratio", reason: "raw pattern: no packets"))
        } else {
            let plannedCount = plan.plannedPacketCount
            let payloadLength = plan.configuration.payloadLength
            var seenValid = Set<Int>()
            var seenAny = Set<Int>()
            var correct = 0, wrong = 0, duplicates = 0, crcFailures = 0, erasureFrames = 0, incomplete = 0
            var bitCorrect = 0, bitSubs = 0, bitErasures = 0
            var rejected = 0
            for event in record.decoderEvents {
                switch event {
                case .candidateRejected:
                    rejected += 1
                case .packet(let packet):
                    let inRange = packet.sequence >= 0 && packet.sequence < plannedCount
                    if inRange { seenAny.insert(packet.sequence) }
                    var referenceMatch: Bool?
                    var duplicate: Bool?
                    if inRange && packet.status != .incomplete {
                        let reference = Bits.msbFirst(plan.frames[packet.sequence].payload)
                        for (index, bit) in packet.payloadBits.enumerated() where index < reference.count {
                            if let bit { if bit == reference[index] { bitCorrect += 1 } else { bitSubs += 1 } } else { bitErasures += 1 }
                        }
                    }
                    switch packet.status {
                    case .valid:
                        if inRange, let payload = packet.payload {
                            duplicate = seenValid.contains(packet.sequence)
                            if duplicate == true {
                                duplicates += 1
                            } else {
                                seenValid.insert(packet.sequence)
                                referenceMatch = payload == plan.frames[packet.sequence].payload
                                if referenceMatch == true { correct += 1 } else { wrong += 1 }
                            }
                        }
                    case .crcFailed: crcFailures += 1
                    case .erasure: erasureFrames += 1
                    case .incomplete: incomplete += 1
                    }
                    packetRows.append(PacketResultRow(sequence: packet.sequence >= 0 ? packet.sequence : nil,
                                                      expectedCount: plannedCount,
                                                      arrivalSeconds: relative(packet.time),
                                                      payloadLength: packet.status == .incomplete ? nil : packet.payloadLength,
                                                      crcValid: packet.status == .valid ? true : (packet.status == .crcFailed ? false : nil),
                                                      referenceMatch: referenceMatch, duplicate: duplicate,
                                                      status: packet.status.rawValue, error: packet.error))
                default:
                    break
                }
            }
            for sequence in 0..<plannedCount where !seenAny.contains(sequence) {
                packetRows.append(PacketResultRow(sequence: sequence, expectedCount: plannedCount, arrivalSeconds: nil,
                                                  payloadLength: nil, crcValid: nil, referenceMatch: nil, duplicate: nil,
                                                  status: "missing", error: "no candidate observed for this sequence"))
            }
            let missing = plannedCount - seenValid.count
            let duration = Double(plan.configuration.durationSeconds)
            let verifiedBits = correct * payloadLength * 8
            metrics.append(Metric.count("planned_packets", plannedCount, method: "fit calculator"))
            metrics.append(Metric.count("unique_packets_correct", correct, method: "CRC-valid, first occurrence, payload equals reference"))
            metrics.append(Metric.ratio("packet_error_rate", numerator: plannedCount - correct, denominator: plannedCount,
                                        method: "(planned unique packets - unique packets correct against reference) / planned"))
            metrics.append(Metric.count("crc_failures", crcFailures, method: "header valid, CRC mismatch (CRC detects, does not correct)"))
            metrics.append(Metric.count("erasure_frames", erasureFrames, method: "frame contained undecided symbols"))
            metrics.append(Metric.count("incomplete_frames", incomplete, method: "signal lost while reading a frame"))
            metrics.append(Metric.count("missing_packets", missing, method: "planned sequences without a CRC-valid observation"))
            metrics.append(Metric.count("wrong_reference_payload", wrong, method: "CRC-valid but payload differs from reference"))
            metrics.append(Metric.count("duplicates", duplicates, method: "repeated CRC-valid sequence"))
            metrics.append(Metric.count("rejected_sync_candidates", rejected, method: "sync matches whose header failed validation (includes the acquisition sync followed by a preamble)"))
            metrics.append(Metric("unique_verified_bytes", units: "bytes", value: Double(correct * payloadLength), method: "unique correct packets x payload length"))
            metrics.append(Metric("measured_goodput", units: "bits/s", value: Double(verifiedBits) / duration,
                                  numerator: Double(verifiedBits), denominator: duration,
                                  method: "correct unique payload bits / configured full trial duration (acquisition, framing, guard and residual OFF included). Receiver-side estimate; boundary from acquisition sync"))
            let payloadSymbols = Double(plannedCount * payloadLength * 8 * plan.configuration.lineCode.symbolsPerBit)
            metrics.append(Metric("actual_overhead_fraction", units: "ratio",
                                  value: plan.symbolBudget > 0 ? 1 - payloadSymbols / Double(plan.symbolBudget) : nil,
                                  numerator: Double(plan.symbolBudget) - payloadSymbols, denominator: Double(plan.symbolBudget),
                                  method: "non-payload symbol slots / configured symbol budget"))
            metrics.append(Metric.ratio("payload_substitution_ber", numerator: bitSubs, denominator: bitCorrect + bitSubs,
                                        method: "payload bits of frames whose header validated, compared at the header's claimed sequence; header corruption can misattribute"))
            metrics.append(Metric.ratio("payload_bit_erasure_rate", numerator: bitErasures, denominator: bitCorrect + bitSubs + bitErasures,
                                        method: "erased payload bits / payload bits of header-valid frames"))
            metrics.append(zeroErrorBound(errors: bitSubs, comparable: bitCorrect + bitSubs))
            metrics.append(Metric.unavailable("forward_error_correction", units: "n/a", reason: "FEC is not implemented in Phase 1"))
            lines.append(ResultLine(label: "Packets correct", value: "\(correct) / \(plannedCount)"))
            lines.append(ResultLine(label: "Packet error rate (PER)",
                                    value: plannedCount > 0 ? String(format: "%.3f (%ld/%ld)", Double(plannedCount - correct) / Double(plannedCount), plannedCount - correct, plannedCount) : "—"))
            lines.append(ResultLine(label: "CRC fail / erased / lost", value: "\(crcFailures) / \(erasureFrames) / \(incomplete)"))
            lines.append(ResultLine(label: "Payload bit errors", value: "\(bitSubs) / \(bitCorrect + bitSubs)"))
            lines.append(ResultLine(label: "Verified goodput", value: String(format: "%.2f bits/s", Double(verifiedBits) / duration)))
        }
        return ReceiverVerification(metrics: metrics, decodedBits: bitRows, packets: packetRows, lines: lines)
    }

    static func zeroErrorBound(errors: Int, comparable: Int) -> Metric {
        guard errors == 0, comparable > 0 else {
            return Metric.unavailable("zero_error_rule_of_three_upper_bound", units: "ratio",
                                      reason: errors > 0 ? "errors observed" : "no comparable bits")
        }
        return Metric("zero_error_rule_of_three_upper_bound", units: "ratio", value: 3.0 / Double(comparable),
                      numerator: 3, denominator: Double(comparable),
                      method: "approximate 95% upper bound 3/n; assumes independent errors, which optical burst errors violate")
    }

    static func receiverCommonMetrics(record: ReceiverRecord, plan: ReferencePlan) -> [Metric] {
        var metrics: [Metric] = []
        metrics.append(Metric.count("frames_delivered", record.frameCount, method: "video data output callbacks"))
        metrics.append(Metric.count("frames_dropped", record.dropCount, method: "didDrop callbacks"))
        metrics.append(Metric.count("frame_timing_gaps", record.timingGapCount, method: "PTS interval > 1.5 x configured frame duration"))
        if let first = record.firstPTS, let last = record.lastPTS, last > first, record.frameCount > 1 {
            metrics.append(Metric("delivered_fps", units: "frames/s", value: Double(record.frameCount - 1) / (last - first),
                                  numerator: Double(record.frameCount - 1), denominator: last - first,
                                  method: "(frames - 1) / PTS span"))
        } else {
            metrics.append(Metric.unavailable("delivered_fps", units: "frames/s", reason: "fewer than two frames"))
        }
        if let summary = Stats.summary(record.frameIntervalsMs) {
            metrics.append(Metric("frame_interval_min", units: "ms", value: summary.min, method: "PTS differences"))
            metrics.append(Metric("frame_interval_median", units: "ms", value: summary.median, method: "PTS differences"))
            metrics.append(Metric("frame_interval_p95", units: "ms", value: summary.p95, method: "PTS differences"))
            metrics.append(Metric("frame_interval_max", units: "ms", value: summary.max, method: "PTS differences"))
        } else {
            metrics.append(Metric.unavailable("frame_interval_median", units: "ms", reason: "no intervals"))
        }
        metrics.append(Metric("brightness_on_mean", units: "normalized luma", value: record.onStats.count > 0 ? record.onStats.mean : nil,
                              denominator: Double(record.onStats.count), method: "ROI mean of samples classified ON",
                              unavailableReason: "no ON samples"))
        metrics.append(Metric("brightness_on_sd", units: "normalized luma", value: record.onStats.standardDeviation,
                              method: "sample standard deviation", unavailableReason: "fewer than two ON samples"))
        metrics.append(Metric("brightness_off_mean", units: "normalized luma", value: record.offStats.count > 0 ? record.offStats.mean : nil,
                              denominator: Double(record.offStats.count), method: "ROI mean of samples classified OFF",
                              unavailableReason: "no OFF samples"))
        metrics.append(Metric("brightness_off_sd", units: "normalized luma", value: record.offStats.standardDeviation,
                              method: "sample standard deviation", unavailableReason: "fewer than two OFF samples"))
        metrics.append(Metric.count("unknown_samples", record.unknownSamples, method: "frames classified UNKNOWN (ambiguous, uncalibrated or low contrast)"))
        metrics.append(Metric("final_level_low", units: "normalized luma", value: record.finalLow, method: "5th percentile of recent ROI samples", unavailableReason: "not calibrated"))
        metrics.append(Metric("final_level_high", units: "normalized luma", value: record.finalHigh, method: "95th percentile of recent ROI samples", unavailableReason: "not calibrated"))
        metrics.append(Metric.count("acquisitions", record.acquisitionTime == nil ? 0 : 1, method: "first acquisition sync observed"))
        metrics.append(Metric.count("sync_detections", record.syncDetections, method: "exact 32-symbol sync word matches while searching"))
        metrics.append(Metric.count("clock_locks", record.clockLockCount, method: "symbol clock phase locks"))
        metrics.append(Metric.count("signal_losses", record.signalLossCount, method: "clock lost (empty slots or no transitions)"))
        let samplesPerSymbol: Double? = {
            guard let first = record.firstPTS, let last = record.lastPTS, last > first, record.frameCount > 1 else { return nil }
            return (Double(record.frameCount - 1) / (last - first)) / Double(plan.configuration.symbolRate)
        }()
        metrics.append(Metric("samples_per_symbol", units: "frames/symbol", value: samplesPerSymbol,
                              method: "delivered fps / configured symbol rate", unavailableReason: "fps unavailable"))
        metrics.append(Metric.count("raw_signal_row_overflow", record.rowOverflow, method: "rows not stored because the bounded buffer was full"))
        return metrics
    }

    static func receiverCommonLines(record: ReceiverRecord) -> [ResultLine] {
        var lines: [ResultLine] = []
        if let first = record.firstPTS, let last = record.lastPTS, last > first, record.frameCount > 1 {
            lines.append(ResultLine(label: "Frame rate (measured)", value: String(format: "%.2f fps", Double(record.frameCount - 1) / (last - first))))
        } else {
            lines.append(ResultLine(label: "Frame rate (measured)", value: "Not measured"))
        }
        lines.append(ResultLine(label: "Dropped frames", value: "\(record.dropCount)"))
        if let period = record.clockPeriodEstimate, record.acquisitionTime != nil {
            lines.append(ResultLine(label: "Recovered symbol rate", value: String(format: "%.2f symbols/s", 1 / period)))
        } else {
            lines.append(ResultLine(label: "Recovered symbol rate", value: "No acquisition"))
        }
        return lines
    }

    public static func summarizeTransmitter(record: TransmitterRecord) -> TransmitterSummary {
        var metrics: [Metric] = []
        let commanded = record.symbolLogs.filter { $0.invocationNanoseconds != nil }
        let deviationsMs = commanded.compactMap { $0.deadlineDeviationNanoseconds }.map { Double($0) / 1e6 }
        let durationsMs = commanded.compactMap { log -> Double? in
            guard let start = log.invocationNanoseconds, let end = log.completionNanoseconds, end >= start else { return nil }
            return Double(end - start) / 1e6
        }
        metrics.append(Metric.count("planned_symbols", record.plan.symbols.count, method: "schedule length"))
        metrics.append(Metric.count("symbols_reached", record.symbolsReached, method: "schedule positions reached before end or stop"))
        metrics.append(Metric.count("commanded_transitions", commanded.count, method: "torch API invocations for state changes"))
        metrics.append(Metric.count("deadline_misses", record.deadlineMisses, method: "invocations more than half a symbol late"))
        metrics.append(Metric.count("torch_errors", record.torchErrors, method: "torch API calls that threw"))
        if let summary = Stats.summary(deviationsMs) {
            metrics.append(Metric("command_deadline_deviation_median", units: "ms", value: summary.median, method: "invocation - scheduled (monotonic)"))
            metrics.append(Metric("command_deadline_deviation_p95", units: "ms", value: summary.p95, method: "invocation - scheduled (monotonic)"))
            metrics.append(Metric("command_deadline_deviation_max", units: "ms", value: summary.max, method: "invocation - scheduled (monotonic)"))
        } else {
            metrics.append(Metric.unavailable("command_deadline_deviation_median", units: "ms", reason: "no commands issued"))
        }
        if let summary = Stats.summary(durationsMs) {
            metrics.append(Metric("command_call_duration_median", units: "ms", value: summary.median, method: "API completion - invocation; not physical LED latency"))
            metrics.append(Metric("command_call_duration_p95", units: "ms", value: summary.p95, method: "API completion - invocation; not physical LED latency"))
            metrics.append(Metric("command_call_duration_max", units: "ms", value: summary.max, method: "API completion - invocation; not physical LED latency"))
        }
        let plannedEnd = record.originNanoseconds + UInt64((Double(record.plan.symbols.count) / Double(record.plan.configuration.symbolRate) * 1e9).rounded())
        if let first = record.firstCommandNanoseconds, let off = record.finalOffNanoseconds, off >= first {
            metrics.append(Metric("optical_activity_duration", units: "s", value: Double(off - first) / 1e9,
                                  method: "first torch command invocation to final OFF invocation (monotonic)"))
        } else {
            metrics.append(Metric.unavailable("optical_activity_duration", units: "s", reason: "no torch command issued"))
        }
        if let off = record.finalOffNanoseconds {
            metrics.append(Metric("final_off_vs_planned_end", units: "ms", value: (Double(off) - Double(plannedEnd)) / 1e6,
                                  method: "final OFF invocation - planned schedule end (negative = stopped early)"))
        }
        metrics.append(Metric("scheduled_duration", units: "s", value: Double(record.plan.symbols.count) / Double(record.plan.configuration.symbolRate),
                              method: "scheduled symbols / rate"))
        metrics.append(Metric("configured_trial_duration", units: "s", value: Double(record.plan.configuration.durationSeconds), method: "configuration"))
        metrics.append(Metric.unavailable("delivery", units: "n/a", reason: "transmitter cannot know what the receiver decoded; analyse paired exports"))
        var lines: [ResultLine] = []
        lines.append(ResultLine(label: "Outcome", value: record.outcome == .completed ? "Emission complete — delivery unknown" : record.outcome.label))
        lines.append(ResultLine(label: "Commanded transitions", value: "\(commanded.count)"))
        if let summary = Stats.summary(deviationsMs) {
            lines.append(ResultLine(label: "Command timing (p95)", value: String(format: "%.2f ms late", summary.p95)))
        }
        lines.append(ResultLine(label: "Deadline misses", value: "\(record.deadlineMisses)"))
        lines.append(ResultLine(label: "Torch errors", value: "\(record.torchErrors)"))
        lines.append(ResultLine(label: "Final OFF", value: record.finalOffError == nil ? "Commanded" : "FAILED"))
        return TransmitterSummary(metrics: metrics, lines: lines)
    }
}
