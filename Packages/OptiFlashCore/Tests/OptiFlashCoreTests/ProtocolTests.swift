import XCTest
@testable import OptiFlashCore

final class ProtocolTests: XCTestCase {
    struct Golden: Decodable {
        struct Fit: Decodable {
            let rate: Double; let duration: Double; let payload: Int; let encoding: String
            let packet_count: Int; let payload_bytes: Int; let symbol_budget: Int
            let symbols_per_packet: Int; let scheduled_symbols: Int; let nominal_goodput_bps: Double; let fits: Bool
        }
        let crc_123456789: String
        let prbs_seed_1_first_16_hex: String
        let frame_tag_1234_seq0_total1_hex: String
        let nrz_A5: String
        let manchester_A5: String
        let fit_examples: [Fit]
    }

    func loadGolden() throws -> Golden {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "golden_vectors", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
    }

    func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testCRCCheckValue() throws {
        let golden = try loadGolden()
        XCTAssertEqual(CRC16.ccittFalse(Array("123456789".utf8)), 0x29B1)
        XCTAssertEqual(String(format: "%04x", CRC16.ccittFalse(Array("123456789".utf8))), golden.crc_123456789)
    }

    func testPRBSMatchesGolden() throws {
        let golden = try loadGolden()
        XCTAssertEqual(hex(XorShift32.bytes(seed: 1, count: 16)!), golden.prbs_seed_1_first_16_hex)
        XCTAssertNil(XorShift32(seed: 0), "zero seed is invalid")
    }

    func testFrameMatchesGolden() throws {
        let golden = try loadGolden()
        let frame = try BenchmarkFrame(sessionTag: 0x1234, sequence: 0, totalPackets: 1, payload: XorShift32.bytes(seed: 1, count: 8)!)
        XCTAssertEqual(hex(frame.serialized()), golden.frame_tag_1234_seq0_total1_hex)
        XCTAssertEqual(try BenchmarkFrame.parse(frame.serialized()), frame)
    }

    func testLineCodesMatchGoldenBitOrder() throws {
        let golden = try loadGolden()
        let bits = Bits.msbFirst([0xA5])
        XCTAssertEqual(Bits.string(LineCode.nrz.encode(bits)), golden.nrz_A5)
        XCTAssertEqual(Bits.string(LineCode.manchester.encode(bits)), golden.manchester_A5)
        XCTAssertEqual(LineCode.manchester.decode(LineCode.manchester.encode(bits)).compactMap { $0 }, bits)
    }

    func testInvalidManchesterPairIsErasure() {
        let decoded = LineCode.manchester.decode([true, true, false, true, false, false, nil, true])
        XCTAssertEqual(decoded, [nil, false, nil, nil])
    }

    func testFitMatchesGolden() throws {
        let golden = try loadGolden()
        for example in golden.fit_examples {
            let code = LineCode(rawValue: example.encoding)!
            let fit = try FitCalculator.framed(rate: example.rate, seconds: example.duration, payloadLength: example.payload, lineCode: code)
            XCTAssertEqual(fit.packetCount, example.packet_count, "\(example.rate) \(example.encoding)")
            XCTAssertEqual(fit.payloadBytes, example.payload_bytes)
            XCTAssertEqual(fit.symbolBudget, example.symbol_budget)
            XCTAssertEqual(fit.symbolsPerPacket, example.symbols_per_packet)
            XCTAssertEqual(fit.scheduledSymbols, example.scheduled_symbols)
            XCTAssertEqual(fit.nominalGoodputBitsPerSecond, example.nominal_goodput_bps, accuracy: 1e-12)
            XCTAssertEqual(fit.fits, example.fits)
        }
        XCTAssertFalse(try FitCalculator.framed(rate: 4, seconds: 15, payloadLength: 8, lineCode: .nrz).fits)
        XCTAssertEqual(try FitCalculator.framed(rate: 40, seconds: 120, payloadLength: 16, lineCode: .nrz).packetCount, 17)
    }

    func testRawFitBlocksTooShortTrial() throws {
        XCTAssertFalse(try FitCalculator.raw(rate: 4, seconds: 15, pattern: .alternating, lineCode: .nrz).fits)
        XCTAssertTrue(try FitCalculator.raw(rate: 4, seconds: 30, pattern: .alternating, lineCode: .nrz).fits)
        let config = TestConfiguration(symbolRate: 4, pattern: .alternating, durationSeconds: 15)
        XCTAssertFalse(config.validate(role: .receiver).isEmpty)
    }

    func testFrameRoundTripAndCorruptionRejection() throws {
        for length in [1, 8, 16, 32] {
            let payload = XorShift32.bytes(seed: 42, count: length)!
            let frame = try BenchmarkFrame(sessionTag: 1, sequence: 0, totalPackets: 1, payload: payload)
            let bytes = frame.serialized()
            for code in LineCode.allCases {
                let decoded = code.decode(code.encode(Bits.msbFirst(bytes)).map { Optional($0) }).map { $0! }
                XCTAssertEqual(Bits.bytes(fromMSBFirst: decoded), bytes)
            }
            var corrupt = bytes
            corrupt[9] ^= 1
            XCTAssertThrowsError(try BenchmarkFrame.parse(corrupt))
            XCTAssertThrowsError(try BenchmarkFrame.parse(Array(bytes.dropLast())), "truncated frame accepted")
        }
    }

    func testHeaderValidation() {
        XCTAssertThrowsError(try BenchmarkFrame.parseHeader([2, 1, 0, 1, 0, 0, 0, 1, 8])) // version
        XCTAssertThrowsError(try BenchmarkFrame.parseHeader([1, 3, 0, 1, 0, 0, 0, 1, 8])) // unknown type (1 = benchmark, 2 = message)
        XCTAssertEqual(try BenchmarkFrame.parseHeader([1, 2, 0, 1, 0, 0, 0, 1, 8]).type, BenchmarkFrame.messageType)
        XCTAssertThrowsError(try BenchmarkFrame.parseHeader([1, 1, 0, 1, 0, 0, 0, 1, 0])) // zero length
        XCTAssertThrowsError(try BenchmarkFrame.parseHeader([1, 1, 0, 1, 0, 0, 0, 1, 33])) // too long
        XCTAssertThrowsError(try BenchmarkFrame.parseHeader([1, 1, 0, 1, 0, 1, 0, 1, 8])) // seq == total
        XCTAssertThrowsError(try BenchmarkFrame(sessionTag: 1, sequence: 0, totalPackets: 1, payload: []))
    }

    func testReferencePlanLayout() throws {
        let config = TestConfiguration(testID: "T1", seed: 9, symbolRate: 40, lineCode: .nrz, pattern: .framed,
                                       durationSeconds: 120, payloadLength: 16)
        let plan = try ReferencePlan(configuration: config)
        XCTAssertEqual(plan.plannedPacketCount, 17)
        XCTAssertEqual(plan.symbols.count, config.framedFit()!.scheduledSymbols)
        XCTAssertEqual(Array(plan.symbols.prefix(64)), Wire.acquisition)
        XCTAssertEqual(Array(plan.symbols.suffix(8)), Array(repeating: false, count: 8))
        XCTAssertLessThanOrEqual(Double(plan.symbols.count) / 40.0, 120.0)
        // Packets use sequential bytes from one generator stream.
        let stream = XorShift32.bytes(seed: 9, count: 32)!
        XCTAssertEqual(plan.frames[0].payload, Array(stream[0..<16]))
        XCTAssertEqual(plan.frames[1].payload, Array(stream[16..<32]))
    }

    func testDecoderConfigurationNeverCarriesSeed() {
        let a = TestConfiguration(testID: "X", seed: 1, symbolRate: 20, pattern: .framed, durationSeconds: 30)
        var b = a
        b.seed = 0xDEADBEEF
        XCTAssertEqual(DecoderConfiguration(configuration: a), DecoderConfiguration(configuration: b))
    }

    func testSessionTagDerivedFromTestID() {
        XCTAssertEqual(TestConfiguration(testID: "123456789").sessionTag, 0x29B1)
    }
}
