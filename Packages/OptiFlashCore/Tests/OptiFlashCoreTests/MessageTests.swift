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

    /// Real torches switch late and unevenly. Every combination here must
    /// deliver the whole message: 10 and 20 symbols/s, 240 and 60 fps, ON lag
    /// or OFF lag up to 30 ms (10/s) / 20 ms (20/s), 3 ms command jitter.
    func testTorchLagAndJitterStillDeliverText() throws {
        // 70 characters = 3 packets, about 105 s at 10/s.
        let text = String("Hey! This message was sent with a flashlight. 100 characters long, ok?? xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx".prefix(70))
        for (rate, maxLag) in [(10, 0.030), (20, 0.020)] {
            let plan = try ReferencePlan(content: .text(text), messageID: 0x0BAD, symbolRate: rate, lineCode: .nrz, torchLevel: 0.05)
            for fps in [240.0, 60.0] where !(rate == 20 && fps == 60) {
                for lag in [0.0, 0.010, maxLag] {
                    for (onDelay, offDelay) in [(lag, 0.0), (0.0, lag * 0.6)] {
                        var camera = SyntheticCamera(fps: fps)
                        camera.onDelay = onDelay
                        camera.offDelay = offDelay
                        camera.edgeJitter = 0.003
                        camera.noise = 0.015
                        camera.seed = UInt64(rate * 1000 + Int(fps) + Int(lag * 1000))
                        let pipeline = receive(plan, camera: camera, rate: rate)
                        XCTAssertEqual(pipeline.snapshot.message?.content, .text(text),
                                       "rate \(rate)/s, \(Int(fps)) fps, on lag \(onDelay), off lag \(offDelay)")
                    }
                }
            }
        }
    }

    /// Black and white areas are long runs of 0x00/0xFF; whitening must keep
    /// the receiver locked through them.
    func testBlackAndWhiteImageWithTorchLag() throws {
        let luma = (0..<(16 * 16)).map { $0 < 128 ? 0.0 : 1.0 }
        let image = try XCTUnwrap(TinyImage.quantize(luma: luma, width: 16, height: 16, bitsPerPixel: 1))
        for rate in [10, 20] {
            let plan = try ReferencePlan(content: .image(image), messageID: 0x0B0B, symbolRate: rate, lineCode: .nrz, torchLevel: 0.05)
            var camera = SyntheticCamera(fps: 240)
            camera.onDelay = 0.015
            camera.edgeJitter = 0.003
            camera.noise = 0.015
            let pipeline = receive(plan, camera: camera, rate: rate)
            XCTAssertEqual(pipeline.snapshot.message?.content, .image(image), "rate \(rate)/s")
        }
    }

    /// Dark-room camera noise before the flash starts must not calibrate or
    /// lock the receiver onto garbage.
    func testNoiseBeforeTransmissionDoesNotSpoilReception() throws {
        let plan = try ReferencePlan(content: .text("noise first"), messageID: 3, symbolRate: 20, lineCode: .nrz, torchLevel: 0.05)
        for seed in UInt64(1)...6 {
            var camera = SyntheticCamera(fps: 240)
            camera.noise = 0.02
            camera.txStart = 4
            camera.seed = seed
            camera.onDelay = 0.01
            let pipeline = receive(plan, camera: camera, rate: 20)
            XCTAssertEqual(pipeline.snapshot.message?.content, .text("noise first"), "seed \(seed)")
        }
    }

    /// Photo-like picture: smooth gradient, a bright disc and fine stripes,
    /// so the dithered result has dark areas, bright areas and detail.
    private func photoLikeLuma(size: Int) -> [Double] {
        (0..<(size * size)).map { index in
            let x = Double(index % size) / Double(size - 1), y = Double(index / size) / Double(size - 1)
            var value = 0.15 + 0.6 * x * y
            if (x - 0.35) * (x - 0.35) + (y - 0.4) * (y - 0.4) < 0.05 { value = 0.95 }
            if y > 0.8 { value = (index % 3 == 0) ? 0.05 : 0.9 }
            return value
        }
    }

    /// Every picture size / gray setting the app can send within the message
    /// torch limit, at both speeds, through a lagging, jittery torch and a
    /// noisy camera: the receiver must rebuild the exact picture.
    func testEverySendableImageOptionArrivesIntact() throws {
        var checked = 0
        for rate in [10, 20] {
            for size in TinyImage.supportedSizes {
                for bpp in TinyImage.supportedBitsPerPixel {
                    let image = try XCTUnwrap(TinyImage.quantize(luma: photoLikeLuma(size: size), width: size, height: size, bitsPerPixel: bpp))
                    let estimate = MessageEstimate(contentBytes: OpticalContent.image(image).serialized().count, symbolRate: rate, lineCode: .nrz)
                    guard estimate.fitsSafetyLimit else {
                        XCTAssertThrowsError(try ReferencePlan(content: .image(image), messageID: 5, symbolRate: rate, lineCode: .nrz, torchLevel: 0.05))
                        continue
                    }
                    let plan = try ReferencePlan(content: .image(image), messageID: UInt16(size * 16 + bpp), symbolRate: rate,
                                                 lineCode: .nrz, torchLevel: 0.05)
                    // One torch model per option (alternating), to keep CI time bounded.
                    let models = [(0.015, 0.0), (0.0, 0.010)]
                    for (onDelay, offDelay) in [models[checked % 2]] {
                        var camera = SyntheticCamera(fps: 240)
                        camera.onDelay = onDelay
                        camera.offDelay = offDelay
                        camera.edgeJitter = 0.003
                        camera.noise = 0.015
                        camera.seed = UInt64(rate * 100 + size * 10 + bpp)
                        let pipeline = receive(plan, camera: camera, rate: rate)
                        let label = "\(size)x\(size) \(1 << bpp) grays at \(rate)/s, on lag \(onDelay), off lag \(offDelay)"
                        XCTAssertEqual(pipeline.snapshot.message?.content, .image(image), label)
                        XCTAssertEqual(pipeline.completionReason(), "message received", label)
                        checked += 1
                    }
                }
            }
        }
        // 6-minute limit: at 10/s everything except 24×24 16 grays and 32×32 16 grays;
        // at 20/s every option (32×32 16 grays takes about 326 s).
        XCTAssertEqual(checked, 7 + 9)
    }

    /// The default picture setting (16×16, 4 grays) also arrives at 60 fps.
    func testDefaultImageAt60FPS() throws {
        let image = try XCTUnwrap(TinyImage.quantize(luma: photoLikeLuma(size: 16), width: 16, height: 16, bitsPerPixel: 2))
        let plan = try ReferencePlan(content: .image(image), messageID: 0x6060, symbolRate: 10, lineCode: .nrz, torchLevel: 0.05)
        var camera = SyntheticCamera(fps: 60)
        camera.onDelay = 0.02
        camera.edgeJitter = 0.003
        camera.noise = 0.015
        XCTAssertEqual(receive(plan, camera: camera, rate: 10).snapshot.message?.content, .image(image))
    }

    /// A lost packet in a picture leaves only that area unknown; a resend of
    /// the same picture completes it.
    func testImageWithDroppedPacketThenResend() throws {
        let image = try XCTUnwrap(TinyImage.quantize(luma: photoLikeLuma(size: 16), width: 16, height: 16, bitsPerPixel: 2))
        let plan = try ReferencePlan(content: .image(image), messageID: 0x7777, symbolRate: 20, lineCode: .nrz, torchLevel: 0.05)
        XCTAssertEqual(plan.frames.count, 3)
        var assembler = MessageAssembler()
        for (index, frame) in plan.frames.enumerated() where index != 1 {
            assembler.add(PacketObservation(status: .valid, sequence: index, totalPackets: 3, payloadLength: frame.payload.count,
                                            payloadBits: [], payload: frame.payload, time: Double(index), error: nil,
                                            frameType: BenchmarkFrame.messageType, sessionTag: frame.sessionTag))
        }
        let partial = try XCTUnwrap(assembler.partialImage)
        XCTAssertEqual(partial.width, 16)
        let known = partial.levels.compactMap { $0 }.count
        XCTAssertGreaterThan(known, 0)
        XCTAssertLessThan(known, 256)
        for (index, level) in partial.levels.enumerated() {
            if let level { XCTAssertEqual(level, image.levels[index]) }
        }
        let missing = plan.frames[1]
        assembler.add(PacketObservation(status: .valid, sequence: 1, totalPackets: 3, payloadLength: missing.payload.count,
                                        payloadBits: [], payload: missing.payload, time: 9, error: nil,
                                        frameType: BenchmarkFrame.messageType, sessionTag: missing.sessionTag))
        XCTAssertEqual(assembler.content, .image(image))
    }

    func testWhiteningRoundTripsAndBreaksRuns() {
        let zeros = [UInt8](repeating: 0, count: 43)
        let whitened = Wire.whitenMessage(zeros)
        XCTAssertEqual(Wire.whitenMessage(whitened), zeros)
        var longest = 0, run = 0, previous: Bool?
        for bit in Bits.msbFirst(whitened) {
            run = bit == previous ? run + 1 : 1
            previous = bit
            longest = max(longest, run)
        }
        XCTAssertLessThan(longest, 16)
        let bits: [Bool?] = Bits.msbFirst(whitened).map { $0 }
        XCTAssertEqual(Wire.whitenMessage(bits: bits).compactMap { $0 }, Bits.msbFirst(zeros))
    }

    func testResendingSameContentFillsGaps() throws {
        var assembler = MessageAssembler()
        let bytes = OpticalContent.text(String(repeating: "abcdefgh", count: 8)).serialized()
        let chunks = stride(from: 0, to: bytes.count, by: 32).map { Array(bytes[$0..<min($0 + 32, bytes.count)]) }
        func observe(_ index: Int) -> PacketObservation {
            PacketObservation(status: .valid, sequence: index, totalPackets: chunks.count, payloadLength: chunks[index].count,
                              payloadBits: [], payload: chunks[index], time: Double(index), error: nil,
                              frameType: BenchmarkFrame.messageType, sessionTag: 77)
        }
        assembler.add(observe(0))
        assembler.add(observe(2))
        XCTAssertFalse(assembler.isComplete)
        // Second send of the same content (same ID): only the missing part is new.
        assembler.add(observe(0))
        assembler.add(observe(1))
        XCTAssertTrue(assembler.isComplete)
        XCTAssertEqual(assembler.duplicates, 1)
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
