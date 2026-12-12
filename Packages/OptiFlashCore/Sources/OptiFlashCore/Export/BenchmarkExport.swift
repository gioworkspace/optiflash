import Foundation

/// Facts about the device and conditions, supplied by the app layer.
public struct ExportContext: Sendable {
    public var sessionID: UUID
    public var appVersion: String
    public var appBuild: String
    public var deviceModel: String
    public var systemName: String
    public var systemVersion: String
    public var startedAt: Date
    public var endedAt: Date
    public var distanceNote: String
    public var ambientNote: String
    public var thermalAtStart: String
    public var thermalAtEnd: String
    public var interruption: String?
    public var stopReason: String?
    public var camera: CameraContext?

    public init(sessionID: UUID, appVersion: String, appBuild: String, deviceModel: String, systemName: String,
                systemVersion: String, startedAt: Date, endedAt: Date, distanceNote: String, ambientNote: String,
                thermalAtStart: String, thermalAtEnd: String, interruption: String?, stopReason: String?,
                camera: CameraContext?) {
        self.sessionID = sessionID
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.deviceModel = deviceModel
        self.systemName = systemName
        self.systemVersion = systemVersion
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.distanceNote = distanceNote
        self.ambientNote = ambientNote
        self.thermalAtStart = thermalAtStart
        self.thermalAtEnd = thermalAtEnd
        self.interruption = interruption
        self.stopReason = stopReason
        self.camera = camera
    }
}

public struct CameraContext: Sendable {
    public var deviceName: String
    public var formatWidth: Int
    public var formatHeight: Int
    public var pixelFormat: String
    public var requestedFPS: Double
    public var configuredMinFrameDuration: Double
    public var configuredMaxFrameDuration: Double
    public var exposureMode: String
    public var exposureDurationSeconds: Double?
    public var iso: Double?
    public var focusLocked: Bool
    public var whiteBalanceLocked: Bool
    public var zoomFactor: Double
    public var roi: PixelRect
    public var roiDevicePoint: PreviewGeometry.Point
    public var roiCrossCheckDeviation: Double?

    public init(deviceName: String, formatWidth: Int, formatHeight: Int, pixelFormat: String, requestedFPS: Double,
                configuredMinFrameDuration: Double, configuredMaxFrameDuration: Double, exposureMode: String,
                exposureDurationSeconds: Double?, iso: Double?, focusLocked: Bool, whiteBalanceLocked: Bool,
                zoomFactor: Double, roi: PixelRect, roiDevicePoint: PreviewGeometry.Point, roiCrossCheckDeviation: Double?) {
        self.deviceName = deviceName
        self.formatWidth = formatWidth
        self.formatHeight = formatHeight
        self.pixelFormat = pixelFormat
        self.requestedFPS = requestedFPS
        self.configuredMinFrameDuration = configuredMinFrameDuration
        self.configuredMaxFrameDuration = configuredMaxFrameDuration
        self.exposureMode = exposureMode
        self.exposureDurationSeconds = exposureDurationSeconds
        self.iso = iso
        self.focusLocked = focusLocked
        self.whiteBalanceLocked = whiteBalanceLocked
        self.zoomFactor = zoomFactor
        self.roi = roi
        self.roiDevicePoint = roiDevicePoint
        self.roiCrossCheckDeviation = roiCrossCheckDeviation
    }
}

public struct ExportFile: Sendable {
    public let name: String
    public let data: Data
}

public struct ExportBundle: Sendable {
    public let folderName: String
    public let files: [ExportFile]
    public let resultLines: [ResultLine]
    public let outcome: String
}

public enum BenchmarkExport {
    public static let schemaVersion = "1.0"

    public static let rawSignalHeader = ["test_id", "event_type", "frame_index", "pts_seconds", "arrival_monotonic_ns",
        "relative_seconds", "frame_interval_ms", "roi_luma", "background_luma", "normalized_luma", "threshold_low",
        "threshold_high", "optical_state", "confidence", "symbol_index", "timing_gap", "drop_reason",
        "exposure_seconds", "iso"]
    public static let transmitterHeader = ["test_id", "event_type", "symbol_index", "expected_state",
        "scheduled_monotonic_ns", "command_needed", "invocation_monotonic_ns", "completion_monotonic_ns",
        "deadline_deviation_ns", "reported_torch_state", "status", "error", "thermal_state"]
    public static let decodedBitsHeader = ["test_id", "bit_index", "relative_seconds", "physical_symbols",
        "decoded_bit", "classification", "reference_index", "reference_bit", "comparison"]
    public static let packetHeader = ["test_id", "sequence", "expected_count", "arrival_seconds", "payload_length",
        "crc_valid", "reference_match", "duplicate", "status", "error"]

    static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    public static func folderName(role: TestRole, configuration: TestConfiguration, context: ExportContext) -> String {
        let stamp = iso.string(from: context.startedAt).replacingOccurrences(of: ":", with: "").replacingOccurrences(of: ".", with: "")
        return "\(role.rawValue)_\(configuration.testID)_\(stamp)"
    }

    static func configurationJSON(_ configuration: TestConfiguration, role: TestRole) -> JSONValue {
        let fit: JSONValue
        if let framed = configuration.framedFit() {
            fit = .object([("packet_count", .int(framed.packetCount)), ("payload_bytes", .int(framed.payloadBytes)),
                           ("symbol_budget", .int(framed.symbolBudget)), ("symbols_per_packet", .int(framed.symbolsPerPacket)),
                           ("scheduled_symbols", .int(framed.scheduledSymbols)),
                           ("nominal_goodput_bps_theoretical", .num(framed.nominalGoodputBitsPerSecond))])
        } else if let raw = configuration.rawFit() {
            fit = .object([("symbol_budget", .int(raw.symbolBudget)), ("data_symbols", .int(raw.dataSymbols)),
                           ("data_bits", .int(raw.dataBits)), ("scheduled_symbols", .int(raw.scheduledSymbols))])
        } else {
            fit = .null
        }
        return .object([
            ("test_id", .string(configuration.testID)),
            ("session_tag_hex", .string(String(format: "%04X", configuration.sessionTag))),
            ("pattern", .string(configuration.pattern.rawValue)),
            ("seed", .integer(Int64(configuration.seed))),
            ("line_code", configuration.pattern.usesLineCode ? .string(configuration.lineCode.rawValue) : .string("N/A (physical pattern)")),
            ("symbol_rate_requested", .integer(Int64(configuration.symbolRate))),
            ("duration_configured_s", .integer(Int64(configuration.durationSeconds))),
            ("payload_length_bytes", configuration.pattern == .framed ? .integer(Int64(configuration.payloadLength)) : .null),
            ("torch_level_requested", role == .transmitter ? .num(configuration.torchLevel) : .null),
            ("torch_level_note", .string("requested API level, not measured light output")),
            ("wire_protocol", .string("benchmark v1 (acquisition 64, preamble 48, final guard 8 symbols)")),
            ("fit", fit)
        ])
    }

    static func sessionJSON(role: TestRole, configuration: TestConfiguration, context: ExportContext, outcome: String) -> JSONValue {
        .object([
            ("session_id", .string(context.sessionID.uuidString)),
            ("role", .string(role.rawValue)),
            ("test_id", .string(configuration.testID)),
            ("started_utc", .string(iso.string(from: context.startedAt))),
            ("ended_utc", .string(iso.string(from: context.endedAt))),
            ("outcome", .string(outcome)),
            ("stop_reason", .str(context.stopReason)),
            ("interruption", .str(context.interruption)),
            ("distance_note_manual", .string(context.distanceNote)),
            ("ambient_note_manual", .string(context.ambientNote))
        ])
    }

    static func hardwareJSON(context: ExportContext) -> JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("app_version", .string(context.appVersion)),
            ("app_build", .string(context.appBuild)),
            ("device_model", .string(context.deviceModel)),
            ("os", .string("\(context.systemName) \(context.systemVersion)"))
        ]
        if let camera = context.camera {
            pairs.append(("camera", .object([
                ("device", .string(camera.deviceName)),
                ("format_width", .int(camera.formatWidth)),
                ("format_height", .int(camera.formatHeight)),
                ("pixel_format", .string(camera.pixelFormat)),
                ("requested_fps", .num(camera.requestedFPS)),
                ("configured_min_frame_duration_s", .num(camera.configuredMinFrameDuration)),
                ("configured_max_frame_duration_s", .num(camera.configuredMaxFrameDuration)),
                ("exposure_mode", .string(camera.exposureMode)),
                ("exposure_duration_s", .num(camera.exposureDurationSeconds)),
                ("iso", .num(camera.iso)),
                ("focus_locked", .bool(camera.focusLocked)),
                ("white_balance_locked", .bool(camera.whiteBalanceLocked)),
                ("zoom_factor", .num(camera.zoomFactor)),
                ("roi_buffer_pixels", .object([("x", .int(camera.roi.x)), ("y", .int(camera.roi.y)),
                                               ("width", .int(camera.roi.width)), ("height", .int(camera.roi.height))])),
                ("roi_device_point", .object([("x", .num(camera.roiDevicePoint.x)), ("y", .num(camera.roiDevicePoint.y))])),
                ("roi_crosscheck_deviation_normalized", .num(camera.roiCrossCheckDeviation))
            ])))
        } else {
            pairs.append(("camera", .null))
        }
        return .object(pairs)
    }

    static let limitations: JSONValue = .array([
        .string("Values are measurements from one run on this hardware, direction and environment; do not extrapolate."),
        .string("Torch API return and reported state are not physical LED transition timestamps."),
        .string("TX and RX monotonic clocks are unrelated; never subtract them. Reconcile paired files offline."),
        .string("Optical transition timing is limited by frame interval and exposure."),
        .string("CRC detects errors; it does not correct them. No FEC in Phase 1."),
        .string("Zero observed errors is not proof of reliability; see sample sizes.")
    ])

    static func manifestJSON(role: TestRole, configuration: TestConfiguration, context: ExportContext, files: [String],
                             notes: [String]) -> JSONValue {
        .object([
            ("schema_version", .string(schemaVersion)),
            ("session_id", .string(context.sessionID.uuidString)),
            ("role", .string(role.rawValue)),
            ("test_id", .string(configuration.testID)),
            ("session_tag_hex", .string(String(format: "%04X", configuration.sessionTag))),
            ("files", .array(files.map { .string($0) })),
            ("notes", .array(notes.map { .string($0) }))
        ])
    }

    // MARK: Transmitter

    public static func transmitter(record: TransmitterRecord, context: ExportContext) -> ExportBundle {
        let configuration = record.plan.configuration
        let summary = BenchmarkVerifier.summarizeTransmitter(record: record)
        let testID = configuration.testID
        var rows: [[String?]] = record.symbolLogs.map { log in
            [testID, "symbol", CSV.field(log.index), log.expectedOn ? "ON" : "OFF", CSV.field(log.scheduledNanoseconds),
             CSV.field(log.commandNeeded), CSV.field(log.invocationNanoseconds), CSV.field(log.completionNanoseconds),
             CSV.field(log.deadlineDeviationNanoseconds),
             log.reportedOn.map { $0 ? "ON" : "OFF" }, log.status, log.error, log.thermal?.rawValue]
        }
        for event in record.safetyEvents {
            rows.append([testID, "safety:\(event.kind)", nil, nil, nil, nil, CSV.field(event.nanoseconds), nil, nil, nil,
                         event.message, nil, event.thermal?.rawValue])
        }
        let transmitterCSV = CSV.document(header: transmitterHeader, rows: rows)
        let timing: JSONValue = .object([
            ("clock_domain", .string("TX process monotonic uptime (DispatchTime.uptimeNanoseconds / mach_absolute_time based), ns")),
            ("monotonic_origin_ns", .uint(record.originNanoseconds)),
            ("origin_definition", .string("scheduled time of symbol 0")),
            ("first_command_ns", .uint(record.firstCommandNanoseconds)),
            ("final_off_ns", .uint(record.finalOffNanoseconds)),
            ("final_off_error", .str(record.finalOffError)),
            ("symbol_period_nominal_s", .num(1.0 / Double(configuration.symbolRate))),
            ("boundary_confidence", .string("command times are API invocation times only; physical light boundaries unknown"))
        ])
        let outcome = record.outcome == .completed ? "emission complete — delivery unknown" : record.outcome.label
        let results: JSONValue = .object([
            ("schemaVersion", .string(schemaVersion)),
            ("session", sessionJSON(role: .transmitter, configuration: configuration, context: context, outcome: outcome)),
            ("configuration", configurationJSON(configuration, role: .transmitter)),
            ("hardware", hardwareJSON(context: context)),
            ("timing", timing),
            ("receiver", .null),
            ("metrics", summary.metrics.json),
            ("safety", .object([
                ("thermal_at_start", .string(context.thermalAtStart)),
                ("thermal_at_end", .string(context.thermalAtEnd)),
                ("events", .array(record.safetyEvents.map { event in
                    .object([("kind", .string(event.kind)), ("monotonic_ns", .uint(event.nanoseconds)),
                             ("message", .string(event.message)), ("thermal", .str(event.thermal?.rawValue))])
                }))
            ])),
            ("recommendation", .object([("value", .null), ("reason", .string("a transmitter run alone cannot support a recommendation"))])),
            ("limitations", limitations),
            ("files", .array(["manifest.json", "benchmark_results.json", "transmitter_log.csv"].map { .string($0) }))
        ])
        let files = [
            ExportFile(name: "benchmark_results.json", data: results.data),
            ExportFile(name: "transmitter_log.csv", data: Data(transmitterCSV.utf8))
        ]
        let manifest = manifestJSON(role: .transmitter, configuration: configuration, context: context,
                                    files: ["manifest.json"] + files.map(\.name),
                                    notes: ["TX cannot observe delivery: no RX metrics are included.",
                                            "One transmitter_log row per planned symbol position reached, plus safety rows."])
        return ExportBundle(folderName: folderName(role: .transmitter, configuration: configuration, context: context),
                            files: [ExportFile(name: "manifest.json", data: manifest.data)] + files,
                            resultLines: summary.lines, outcome: outcome)
    }

    // MARK: Receiver

    public static func receiver(record: ReceiverRecord, plan: ReferencePlan, context: ExportContext,
                                outcome: String) -> ExportBundle {
        let configuration = plan.configuration
        let verification = BenchmarkVerifier.verifyReceiver(record: record, plan: plan)
        let testID = configuration.testID
        let rawRows: [[String?]] = record.rows.map { row in
            [testID, row.eventType.rawValue, CSV.field(row.frameIndex), CSV.field(row.ptsSeconds),
             CSV.field(row.arrivalNanoseconds), CSV.field(row.relativeSeconds), CSV.field(row.frameIntervalMs),
             CSV.field(row.roiLuma), CSV.field(row.backgroundLuma), CSV.field(row.normalizedLuma),
             CSV.field(row.thresholdLow), CSV.field(row.thresholdHigh), row.state?.rawValue,
             CSV.field(row.confidence), CSV.field(row.symbolIndex), CSV.field(row.timingGap), row.dropReason,
             CSV.field(row.exposureSeconds), CSV.field(row.iso)]
        }
        let bitRows: [[String?]] = verification.decodedBits.map { row in
            [testID, CSV.field(row.bitIndex), CSV.field(row.relativeSeconds), row.physicalSymbols,
             row.decodedBit.map { $0 ? "1" : "0" }, row.classification, CSV.field(row.referenceIndex),
             row.referenceBit.map { $0 ? "1" : "0" }, row.comparison]
        }
        var files = [
            ExportFile(name: "raw_signal.csv", data: Data(CSV.document(header: rawSignalHeader, rows: rawRows).utf8)),
            ExportFile(name: "decoded_bits.csv", data: Data(CSV.document(header: decodedBitsHeader, rows: bitRows).utf8))
        ]
        var notes = ["Receiver started before the transmitter; trial boundary estimated from the acquisition sync.",
                     "decoded_bits reference columns were filled after independent decoding."]
        if configuration.pattern == .framed {
            let packetRows: [[String?]] = verification.packets.map { row in
                [testID, CSV.field(row.sequence), CSV.field(row.expectedCount), CSV.field(row.arrivalSeconds),
                 CSV.field(row.payloadLength), CSV.field(row.crcValid), CSV.field(row.referenceMatch),
                 CSV.field(row.duplicate), row.status, row.error]
            }
            files.append(ExportFile(name: "packet_results.csv", data: Data(CSV.document(header: packetHeader, rows: packetRows).utf8)))
        } else {
            notes.append("Raw pattern: packet_results.csv not produced (no packets).")
        }
        notes.append("row_brightness.csv (optional rolling-shutter diagnostic) is not produced in Phase 1.")
        let timing: JSONValue = .object([
            ("clock_domains", .object([
                ("pts_seconds", .string("capture session synchronization clock (host time), seconds")),
                ("arrival_monotonic_ns", .string("RX process monotonic uptime at callback, ns; separate from PTS")),
                ("relative_seconds", .string("raw_signal: PTS - first PTS; decoded_bits/packet_results: PTS-domain time - estimated trial start"))
            ])),
            ("first_pts_s", .num(record.firstPTS)),
            ("last_pts_s", .num(record.lastPTS)),
            ("acquisition_sync_time_pts_s", .num(record.acquisitionTime)),
            ("estimated_trial_start_pts_s", .num(record.estimatedTrialStart)),
            ("boundary_confidence", .string(record.acquisitionTime == nil
                ? "no acquisition: trial boundaries unknown"
                : "estimated from acquisition sync; uncertainty about one frame interval plus exposure")),
            ("sample_time_definition", .string("PTS + exposure/2 used for symbol slicing"))
        ])
        let receiver: JSONValue = .object([
            ("threshold_mode", { () -> JSONValue in
                switch record.thresholdMode {
                case .automatic: return .string("automatic (5th/95th percentile, 15% hysteresis)")
                case .manual(let level): return .string("manual level \(CSV.formatNumber(level))")
                }
            }()),
            ("symbol_period_estimate_s", .num(record.clockPeriodEstimate)),
            ("decoder", .string("sync search only while searching; whole-frame consumption; reference never used"))
        ])
        let results: JSONValue = .object([
            ("schemaVersion", .string(schemaVersion)),
            ("session", sessionJSON(role: .receiver, configuration: configuration, context: context, outcome: outcome)),
            ("configuration", configurationJSON(configuration, role: .receiver)),
            ("hardware", hardwareJSON(context: context)),
            ("timing", timing),
            ("receiver", receiver),
            ("metrics", verification.metrics.json),
            ("safety", .object([
                ("thermal_at_start", .string(context.thermalAtStart)),
                ("thermal_at_end", .string(context.thermalAtEnd)),
                ("stop_reason", .str(context.stopReason))
            ])),
            ("recommendation", .object([("value", .null), ("reason", .string("provisional recommendations need repeated paired runs reviewed offline"))])),
            ("limitations", limitations),
            ("files", .array((["manifest.json", "benchmark_results.json"] + files.map(\.name)).map { .string($0) }))
        ])
        files.insert(ExportFile(name: "benchmark_results.json", data: results.data), at: 0)
        let manifest = manifestJSON(role: .receiver, configuration: configuration, context: context,
                                    files: ["manifest.json"] + files.map(\.name), notes: notes)
        return ExportBundle(folderName: folderName(role: .receiver, configuration: configuration, context: context),
                            files: [ExportFile(name: "manifest.json", data: manifest.data)] + files,
                            resultLines: verification.lines, outcome: outcome)
    }

    public static let decoderEventHeader = ["test_id", "pts_seconds", "event", "sequence", "total_packets",
        "payload_length", "status", "message_id_hex", "detail"]

    /// Light-message receive log: raw camera signal and every decoder event,
    /// so a failed reception can be diagnosed offline. The message content is
    /// included only as the receiver verified it.
    public static func messageReceiver(record: ReceiverRecord, message: MessageAssembler?, context: ExportContext,
                                       outcome: String) -> ExportBundle {
        let configuration = record.configuration ?? TestConfiguration(testID: "RXMSG")
        let testID = configuration.testID
        let rawRows: [[String?]] = record.rows.map { row in
            [testID, row.eventType.rawValue, CSV.field(row.frameIndex), CSV.field(row.ptsSeconds),
             CSV.field(row.arrivalNanoseconds), CSV.field(row.relativeSeconds), CSV.field(row.frameIntervalMs),
             CSV.field(row.roiLuma), CSV.field(row.backgroundLuma), CSV.field(row.normalizedLuma),
             CSV.field(row.thresholdLow), CSV.field(row.thresholdHigh), row.state?.rawValue,
             CSV.field(row.confidence), CSV.field(row.symbolIndex), CSV.field(row.timingGap), row.dropReason,
             CSV.field(row.exposureSeconds), CSV.field(row.iso)]
        }
        var eventRows: [[String?]] = []
        for event in record.decoderEvents {
            switch event {
            case .acquisition(let time):
                eventRows.append([testID, CSV.field(time), "acquisition", nil, nil, nil, nil, nil, nil])
            case .packet(let packet):
                eventRows.append([testID, CSV.field(packet.time), "packet", CSV.field(packet.sequence),
                                  CSV.field(packet.totalPackets), CSV.field(packet.payloadLength), packet.status.rawValue,
                                  String(format: "%04X", packet.sessionTag), packet.error])
            case .candidateRejected(let time, let reason):
                eventRows.append([testID, CSV.field(time), "candidate_rejected", nil, nil, nil, nil, nil, reason])
            case .signalLost(let time, let reason):
                eventRows.append([testID, CSV.field(time), "signal_lost", nil, nil, nil, nil, nil, reason])
            case .rawSymbol, .rawComplete:
                break
            }
        }
        let files = [
            ExportFile(name: "raw_signal.csv", data: Data(CSV.document(header: rawSignalHeader, rows: rawRows).utf8)),
            ExportFile(name: "decoder_events.csv", data: Data(CSV.document(header: decoderEventHeader, rows: eventRows).utf8))
        ]
        var content: JSONValue = .null
        switch message?.content {
        case .text(let text): content = .object([("kind", .string("text")), ("text", .string(text))])
        case .image(let image): content = .object([("kind", .string("image")), ("width", .int(image.width)),
                                                   ("height", .int(image.height)), ("bits_per_pixel", .int(image.bitsPerPixel))])
        case nil: break
        }
        let frameIntervals = record.frameIntervalsMs
        let meanInterval = frameIntervals.isEmpty ? nil : frameIntervals.reduce(0, +) / Double(frameIntervals.count)
        let results: JSONValue = .object([
            ("schemaVersion", .string(schemaVersion)),
            ("session", sessionJSON(role: .receiver, configuration: configuration, context: context, outcome: outcome)),
            ("hardware", hardwareJSON(context: context)),
            ("message", .object([
                ("symbol_rate", .int(configuration.symbolRate)),
                ("line_code", .string(configuration.lineCode.rawValue)),
                ("message_id_hex", .str(message?.messageID.map { String(format: "%04X", $0) })),
                ("packets_received", .int(message?.receivedPackets)),
                ("packets_total", .int(message?.totalPackets)),
                ("crc_failures", .int(message?.crcFailures)),
                ("erasures_or_incomplete", .int(message?.erasures)),
                ("duplicates", .int(message?.duplicates)),
                ("complete", .bool(message?.isComplete ?? false)),
                ("content", content)
            ])),
            ("receiver", .object([
                ("frames", .int(record.frameCount)),
                ("drops", .int(record.dropCount)),
                ("mean_frame_interval_ms", .num(meanInterval)),
                ("acquisition_pts_s", .num(record.acquisitionTime)),
                ("sync_detections", .int(record.syncDetections)),
                ("clock_locks", .int(record.clockLockCount)),
                ("signal_losses", .int(record.signalLossCount)),
                ("symbol_period_estimate_s", .num(record.clockPeriodEstimate)),
                ("on_level_mean", .num(record.onStats.count > 0 ? record.onStats.mean : nil)),
                ("off_level_mean", .num(record.offStats.count > 0 ? record.offStats.mean : nil)),
                ("unknown_samples", .int(record.unknownSamples)),
                ("row_overflow", .int(record.rowOverflow))
            ])),
            ("files", .array((["manifest.json", "message_results.json"] + files.map(\.name)).map { .string($0) }))
        ])
        let all = [ExportFile(name: "message_results.json", data: results.data)] + files
        let manifest = manifestJSON(role: .receiver, configuration: configuration, context: context,
                                    files: ["manifest.json"] + all.map(\.name),
                                    notes: ["Light message receive log for diagnosis. No reference payload is used."])
        return ExportBundle(folderName: folderName(role: .receiver, configuration: configuration, context: context),
                            files: [ExportFile(name: "manifest.json", data: manifest.data)] + all,
                            resultLines: [ResultLine(label: "Outcome", value: outcome),
                                          ResultLine(label: "Packets", value: "\(message?.receivedPackets ?? 0)/\(message?.totalPackets ?? 0)"),
                                          ResultLine(label: "Damaged packets", value: "\((message?.crcFailures ?? 0) + (message?.erasures ?? 0))")],
                            outcome: outcome)
    }

    /// Writes each file atomically into `directory/folderName`.
    @discardableResult
    public static func write(_ bundle: ExportBundle, into directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent(bundle.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in bundle.files {
            try file.data.write(to: folder.appendingPathComponent(file.name), options: .atomic)
        }
        return folder
    }
}
