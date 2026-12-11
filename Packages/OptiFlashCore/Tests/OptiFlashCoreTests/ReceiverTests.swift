import XCTest
@testable import OptiFlashCore

/// Synthetic-signal decoder tests. These exercise software only; none of these
/// numbers are optical measurements.
final class ReceiverTests: XCTestCase {
    func framed(_ code: LineCode, rate: Int = 10, seconds: Int = 60, seed: UInt32 = 5, payload: Int = 8) -> TestConfiguration {
        TestConfiguration(testID: "SYN1", seed: seed, symbolRate: rate, lineCode: code, pattern: .framed,
                          durationSeconds: seconds, payloadLength: payload)
    }

    func testCleanFramedNRZDecodesEveryPacket() throws {
        let config = framed(.nrz)
        let (record, verification, plan) = try runReceiver(configuration: config, camera: SyntheticCamera())
        XCTAssertNotNil(record.acquisitionTime)
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, Double(plan.plannedPacketCount))
        XCTAssertEqual(metric(verification, "packet_error_rate")?.value, 0)
        XCTAssertGreaterThan(plan.plannedPacketCount, 0)
    }

    func testCleanFramedManchesterDecodesEveryPacket() throws {
        let config = framed(.manchester, rate: 20)
        let (_, verification, plan) = try runReceiver(configuration: config, camera: SyntheticCamera(fps: 120))
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, Double(plan.plannedPacketCount))
    }

    func testUnknownPayloadDecodedIndependentlyAndMismatchFlagged() throws {
        // Transmitter used a different seed: decoder must still parse CRC-valid
        // frames; only the verifier marks them as wrong payload.
        let rx = framed(.nrz, seed: 5)
        var tx = rx
        tx.seed = 777
        let (record, verification, plan) = try runReceiver(configuration: rx, transmitted: tx, camera: SyntheticCamera())
        let valid = record.decoderEvents.filter { if case .packet(let p) = $0 { return p.status == .valid } else { return false } }
        XCTAssertEqual(valid.count, plan.plannedPacketCount)
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, 0)
        XCTAssertEqual(metric(verification, "wrong_reference_payload")?.value, Double(plan.plannedPacketCount))
        XCTAssertEqual(metric(verification, "packet_error_rate")?.value, 1)
    }

    func testBlockedPathYieldsNoPacketsAndAllMissing() throws {
        let config = framed(.nrz)
        var camera = SyntheticCamera()
        camera.blocked = true
        let (record, verification, plan) = try runReceiver(configuration: config, camera: camera)
        XCTAssertNil(record.acquisitionTime)
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, 0)
        XCTAssertEqual(metric(verification, "missing_packets")?.value, Double(plan.plannedPacketCount))
        XCTAssertEqual(verification.packets.filter { $0.status == "missing" }.count, plan.plannedPacketCount)
        XCTAssertEqual(metric(verification, "packet_error_rate")?.value, 1)
    }

    func testJitterDropsAndDriftStillDecodeAtModerateOversampling() throws {
        let config = framed(.nrz, rate: 10, seconds: 60)
        var camera = SyntheticCamera(fps: 60)
        camera.jitter = 0.002
        camera.dropProbability = 0.03
        camera.clockDrift = 0.01
        camera.noise = 0.03
        let (_, verification, plan) = try runReceiver(configuration: config, camera: camera)
        let correct = metric(verification, "unique_packets_correct")?.value ?? 0
        XCTAssertGreaterThanOrEqual(correct, Double(plan.plannedPacketCount - 1))
    }

    func testFramedAtTwoPointFourSamplesPerSymbol() throws {
        let config = framed(.nrz, rate: 100, seconds: 30, payload: 16)
        var camera = SyntheticCamera(fps: 240)
        camera.jitter = 0.0003
        let (_, verification, plan) = try runReceiver(configuration: config, camera: camera)
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, Double(plan.plannedPacketCount))
    }

    func testRawLongRunsWithDrift() throws {
        let config = TestConfiguration(testID: "LR", seed: 1, symbolRate: 20, pattern: .longRuns, durationSeconds: 30)
        var camera = SyntheticCamera(fps: 120)
        camera.clockDrift = 0.015
        let (_, verification, _) = try runReceiver(configuration: config, camera: camera)
        let substitutionRate = try XCTUnwrap(metric(verification, "symbol_substitution_rate")?.value)
        XCTAssertLessThan(substitutionRate, 0.01)
    }

    func testRawPRBSBitErrorRateAvailableAndPacketsUnavailable() throws {
        let config = TestConfiguration(testID: "PR", seed: 3, symbolRate: 10, lineCode: .manchester, pattern: .prbs, durationSeconds: 30)
        let (_, verification, _) = try runReceiver(configuration: config, camera: SyntheticCamera(fps: 60))
        XCTAssertEqual(metric(verification, "substitution_ber")?.value, 0)
        XCTAssertNil(metric(verification, "packet_error_rate")?.value)
        XCTAssertTrue(verification.packets.isEmpty)
    }

    func testUndersamplingProducesErasuresNotInventedSymbols() throws {
        // 100 symbols/s observed at 30 fps: far below one sample per symbol.
        let config = TestConfiguration(testID: "US", seed: 1, symbolRate: 100, pattern: .alternating, durationSeconds: 15)
        let (_, verification, _) = try runReceiver(configuration: config, camera: SyntheticCamera(fps: 30))
        let erasure = try XCTUnwrap(metric(verification, "symbol_erasure_rate")?.value)
        XCTAssertGreaterThan(erasure, 0.5)
    }

    func testClippedNoContrastIsUnknown() {
        let classifier = LevelClassifier(windowSeconds: 2)
        var last: ClassifiedSample?
        for i in 0..<100 { last = classifier.classify(time: Double(i) / 60, signal: 1.0) }
        XCTAssertEqual(last?.state, .unknown)
        XCTAssertNil(last?.normalized)
    }

    func testAmbiguousLevelIsUnknown() {
        let classifier = LevelClassifier(windowSeconds: 2)
        for i in 0..<120 { _ = classifier.classify(time: Double(i) / 60, signal: i % 2 == 0 ? 0.1 : 0.9) }
        XCTAssertEqual(classifier.classify(time: 2.01, signal: 0.5).state, .unknown)
        XCTAssertEqual(classifier.classify(time: 2.02, signal: 0.88).state, .on)
        XCTAssertEqual(classifier.classify(time: 2.03, signal: 0.12).state, .off)
    }

    func testSyncWordInsidePayloadIsNotAcceptedMidFrame() throws {
        // Build a frame whose payload contains the sync word itself.
        let payload: [UInt8] = [0xD3, 0x91, 0xC5, 0xA7, 0xD3, 0x91, 0xC5, 0xA7]
        let tag = TestConfiguration(testID: "SW").sessionTag
        let frame = try BenchmarkFrame(sessionTag: tag, sequence: 0, totalPackets: 1, payload: payload)
        let symbols = Wire.acquisition + Wire.packetPreamble + LineCode.nrz.encode(Bits.msbFirst(frame.serialized())) + Array(repeating: false, count: 8)
        let decoder = StreamDecoder(configuration: DecoderConfiguration(pattern: .framed, lineCode: .nrz, sessionTag: tag,
                                                                       plannedPacketCount: 1, plannedRawDataSymbols: 0))
        var events: [DecoderEvent] = []
        for (index, value) in symbols.enumerated() {
            events += decoder.push(.symbol(RecoveredSymbol(index: index, value: value, slotStart: Double(index), knownSamples: 3, mixed: false)))
        }
        let packets = events.compactMap { event -> PacketObservation? in if case .packet(let p) = event { return p } else { return nil } }
        XCTAssertEqual(packets.count, 1)
        XCTAssertEqual(packets.first?.status, .valid)
        XCTAssertEqual(packets.first?.payload, payload)
    }

    func testErasedSymbolInFrameIsNotGuessed() throws {
        let tag = TestConfiguration(testID: "ER").sessionTag
        let frame = try BenchmarkFrame(sessionTag: tag, sequence: 0, totalPackets: 1, payload: [1, 2, 3, 4, 5, 6, 7, 8])
        var symbols: [Bool?] = (Wire.acquisition + Wire.packetPreamble + LineCode.manchester.encode(Bits.msbFirst(frame.serialized()))).map { $0 }
        symbols[64 + 48 + 9 * 16 + 5] = nil   // inside payload
        let decoder = StreamDecoder(configuration: DecoderConfiguration(pattern: .framed, lineCode: .manchester, sessionTag: tag,
                                                                       plannedPacketCount: 1, plannedRawDataSymbols: 0))
        var events: [DecoderEvent] = []
        for (index, value) in symbols.enumerated() {
            events += decoder.push(.symbol(RecoveredSymbol(index: index, value: value, slotStart: Double(index), knownSamples: 3, mixed: false)))
        }
        let packets = events.compactMap { event -> PacketObservation? in if case .packet(let p) = event { return p } else { return nil } }
        XCTAssertEqual(packets.first?.status, .erasure)
        XCTAssertNil(packets.first?.payload)
    }

    func testDuplicateAndOutOfRangeHandling() throws {
        let config = framed(.nrz, rate: 10, seconds: 60)
        let plan = try ReferencePlan(configuration: config)
        let good = plan.frames[0]
        let observation = PacketObservation(status: .valid, sequence: 0, totalPackets: plan.plannedPacketCount, payloadLength: 8,
                                            payloadBits: Bits.msbFirst(good.payload).map { $0 }, payload: good.payload, time: 0, error: nil)
        let record = ReceiverRecord(configuration: config, rows: [], rowOverflow: 0,
                                    decoderEvents: [.acquisition(time: 0), .packet(observation), .packet(observation)],
                                    firstPTS: 0, lastPTS: 60, frameCount: 3600, dropCount: 0, frameIntervalsMs: [16.7],
                                    timingGapCount: 0, acquisitionTime: 0, estimatedTrialStart: 0, clockPeriodEstimate: 0.1,
                                    clockLockCount: 1, signalLossCount: 0, syncDetections: 2, onStats: RunningStats(),
                                    offStats: RunningStats(), unknownSamples: 0, finalLow: 0.2, finalHigh: 0.8,
                                    thresholdMode: .automatic)
        let verification = BenchmarkVerifier.verifyReceiver(record: record, plan: plan)
        XCTAssertEqual(metric(verification, "duplicates")?.value, 1)
        XCTAssertEqual(metric(verification, "unique_packets_correct")?.value, 1)
        XCTAssertEqual(metric(verification, "missing_packets")?.value, Double(plan.plannedPacketCount - 1))
    }

    func testMonitorModeRecordsNothing() {
        let pipeline = ReceiverPipeline(configuration: nil, thresholdMode: .automatic, expectedFrameInterval: 1 / 60)
        for frame in SyntheticCamera().frames(for: Wire.acquisition, rate: 10) { pipeline.ingest(frame) }
        let record = pipeline.finish()
        XCTAssertTrue(record.rows.isEmpty)
        XCTAssertTrue(record.decoderEvents.isEmpty)
    }
}
