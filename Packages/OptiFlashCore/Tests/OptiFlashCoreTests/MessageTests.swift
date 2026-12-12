import XCTest
@testable import OptiFlashCore

/// Light message (text and tiny image) software tests with the synthetic
/// camera. Software only: these are not optical measurements.
final class MessageTests: XCTestCase {
    private func receive(_ plan: ReferencePlan, camera: SyntheticCamera, rate: Int, lineCode: LineCode = .nrz) -> ReceiverPipeline {
        let rx = TestConfiguration(testID: "RXMSG", symbolRate: rate, lineCode: lineCode, pattern: .framed)
        let pipeline = ReceiverPipeline(configuration: rx, thresholdMode: .automatic, expectedFrameInterval: 1 / camera.fps,
                                        messageMode: true)
        for frame in camera.frames(for: plan.symbols, rate: Double(rate)) { pipeline.ingest(frame) }
        return pipeline
    }

    func testTextRoundTripAt10PerSecond() throws {
        let text = "Hello by light! ✨"
        let plan = try ReferencePlan(content: .text(text), messageID: 0x1234, symbolRate: 10, lineCode: .nrz, torchLevel: 0.05)
        XCTAssertEqual(plan.frames.count, 1)
        XCTAssertTrue(plan.frames.allSatisfy { $0.type == BenchmarkFrame.messageType })
        let pipeline = receive(plan, camera: SyntheticCamera(fps: 240), rate: 10)
        let message = try XCTUnwrap(pipeline.snapshot.message)
        XCTAssertTrue(message.isComplete)
        XCTAssertEqual(message.messageID, 0x1234)
        XCTAssertEqual(message.content, .text(text))
        XCTAssertEqual(pipeline.completionReason(), "message received")
    }

    func testMultiPartTextAt20PerSecondWithJitterAndDrops() throws {
        let text = String(repeating: "OptiFlash multi-part message. ", count: 4)
        let plan = try ReferencePlan(content: .text(text), messageID: 7, symbolRate: 20, lineCode: .nrz, torchLevel: 0.05)
        XCTAssertGreaterThan(plan.frames.count, 3)
        var camera = SyntheticCamera(fps: 240)
        camera.jitter = 0.0008
        camera.dropProbability = 0.005
        camera.clockDrift = 0.005
        let pipeline = receive(plan, camera: camera, rate: 20)
        XCTAssertEqual(pipeline.snapshot.message?.content, .text(text))
    }

    func testImageRoundTripAndPartialPixels() throws {
        let luma = (0..<(24 * 24)).map { Double($0 % 24) / 23 }
        let image = try XCTUnwrap(TinyImage.quantize(luma: luma, width: 24, height: 24, bitsPerPixel: 2))
        let plan = try ReferencePlan(content: .image(image), messageID: 99, symbolRate: 20, lineCode: .nrz, torchLevel: 0.05)
        let pipeline = receive(plan, camera: SyntheticCamera(fps: 240), rate: 20)
        let message = try XCTUnwrap(pipeline.snapshot.message)
        XCTAssertEqual(message.content, .image(image))
        let partial = try XCTUnwrap(message.partialImage)
        XCTAssertEqual(partial.width, 24)
        XCTAssertTrue(partial.levels.allSatisfy { $0 != nil })
    }

    func testBlockedPathReceivesNothing() throws {
        let plan = try ReferencePlan(content: .text("secret"), messageID: 1, symbolRate: 10, lineCode: .nrz, torchLevel: 0.05)
        var camera = SyntheticCamera(fps: 240)
        camera.blocked = true
        let pipeline = receive(plan, camera: camera, rate: 10)
        XCTAssertEqual(pipeline.snapshot.message?.receivedPackets, 0)
        XCTAssertNil(pipeline.snapshot.message?.content)
    }

    func testMissingPartIsShownAsGapNotGuessed() throws {
        var assembler = MessageAssembler()
        let bytes = OpticalContent.text(String(repeating: "abcdefgh", count: 8)).serialized()
        let chunks = stride(from: 0, to: bytes.count, by: 32).map { Array(bytes[$0..<min($0 + 32, bytes.count)]) }
        for (index, chunk) in chunks.enumerated() where index != 1 {
            assembler.add(PacketObservation(status: .valid, sequence: index, totalPackets: chunks.count, payloadLength: chunk.count,
                                            payloadBits: [], payload: chunk, time: Double(index), error: nil,
                                            frameType: BenchmarkFrame.messageType, sessionTag: 5))
        }
        XCTAssertFalse(assembler.isComplete)
        XCTAssertNil(assembler.content)
        XCTAssertTrue(assembler.partialText?.contains("[missing part 2]") ?? false)
    }

    func testBenchmarkDecoderIgnoresMessagesAndViceVersa() throws {
        let plan = try ReferencePlan(content: .text("hi"), messageID: 1, symbolRate: 10, lineCode: .nrz, torchLevel: 0.05)
        let benchmark = TestConfiguration(testID: "SYN1", symbolRate: 10, lineCode: .nrz, pattern: .framed, durationSeconds: 60, payloadLength: 8)
        let pipeline = ReceiverPipeline(configuration: benchmark, thresholdMode: .automatic, expectedFrameInterval: 1 / 240.0)
        for frame in SyntheticCamera(fps: 240).frames(for: plan.symbols, rate: 10) { pipeline.ingest(frame) }
        XCTAssertEqual(pipeline.snapshot.packetsValid, 0)
    }

    func testSafetyLimitAndEstimate() {
        let estimate = MessageEstimate(contentBytes: 33, symbolRate: 10, lineCode: .nrz)
        XCTAssertEqual(estimate.packets, 2)
        XCTAssertEqual(estimate.symbols, 72 + (48 + 43 * 8) + (48 + 12 * 8))
        XCTAssertThrowsError(try ReferencePlan(content: .text(String(repeating: "x", count: 600)), messageID: 1, symbolRate: 10,
                                               lineCode: .nrz, torchLevel: 0.05))
        XCTAssertThrowsError(try ReferencePlan(content: .text(""), messageID: 1, symbolRate: 10, lineCode: .nrz, torchLevel: 0.05))
    }

    func testImagePackingRoundTrip() throws {
        for bpp in TinyImage.supportedBitsPerPixel {
            let levels = (0..<(16 * 16)).map { UInt8($0 % (1 << bpp)) }
            let image = try XCTUnwrap(TinyImage(width: 16, height: 16, bitsPerPixel: bpp, levels: levels))
            XCTAssertEqual(OpticalContent.decode(OpticalContent.image(image).serialized()), .image(image))
        }
    }
}
