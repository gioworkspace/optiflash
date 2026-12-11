import XCTest
@testable import OptiFlashCore

final class GeometryTests: XCTestCase {
    typealias P = PreviewGeometry.Point
    typealias S = PreviewGeometry.Size

    func testPortraitCenterAndCorners() {
        // 1920x1080 landscape buffer shown rotated 90° in a 9:16 layer (no crop).
        let g = PreviewGeometry(layerSize: S(width: 360, height: 640), bufferSize: S(width: 1920, height: 1080))
        let center = g.devicePoint(fromLayerPoint: P(x: 180, y: 320))
        XCTAssertEqual(center.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(center.y, 0.5, accuracy: 1e-9)
        // Top-left of the portrait layer is the sensor's top-right in landscape-right.
        let topLeft = g.devicePoint(fromLayerPoint: P(x: 0, y: 0))
        XCTAssertEqual(topLeft.x, 0, accuracy: 1e-9)
        XCTAssertEqual(topLeft.y, 1, accuracy: 1e-9)
        let topRight = g.devicePoint(fromLayerPoint: P(x: 360, y: 0))
        XCTAssertEqual(topRight.x, 0, accuracy: 1e-9)
        XCTAssertEqual(topRight.y, 0, accuracy: 1e-9)
    }

    func testAspectFillCropOfWidePreview() {
        // Wide 400x200 preview box over a portrait-rotated 1080x1920 image:
        // scale = max(400/1080, 200/1920) = 0.37037; displayed height 711 pt, so
        // only the central 200 pt (28%) of the image height is visible.
        let g = PreviewGeometry(layerSize: S(width: 400, height: 200), bufferSize: S(width: 1920, height: 1080))
        XCTAssertEqual(g.scale, 400.0 / 1080.0, accuracy: 1e-12)
        let top = g.devicePoint(fromLayerPoint: P(x: 200, y: 0))
        let bottom = g.devicePoint(fromLayerPoint: P(x: 200, y: 200))
        let visible = (bottom.x - top.x)
        XCTAssertEqual(visible, 200 / (1920 * g.scale), accuracy: 1e-9)
        XCTAssertEqual((top.x + bottom.x) / 2, 0.5, accuracy: 1e-9)
    }

    func testRoundTripAllRotationsAndMirroring() {
        for rotation in [0, 90, 180, 270] {
            for mirrored in [false, true] {
                let g = PreviewGeometry(layerSize: S(width: 390, height: 240), bufferSize: S(width: 1280, height: 720),
                                        rotationDegrees: rotation, mirrored: mirrored)
                for point in [P(x: 10, y: 20), P(x: 195, y: 120), P(x: 380, y: 5)] {
                    let back = g.layerPoint(fromDevicePoint: g.devicePoint(fromLayerPoint: point))
                    XCTAssertEqual(back.x, point.x, accuracy: 1e-6, "rot \(rotation) mirror \(mirrored)")
                    XCTAssertEqual(back.y, point.y, accuracy: 1e-6)
                }
            }
        }
    }

    func testROISizeFollowsScale() {
        let g = PreviewGeometry(layerSize: S(width: 400, height: 200), bufferSize: S(width: 1920, height: 1080))
        let roi = g.bufferROI(center: P(x: 200, y: 100), sidePoints: 40)
        XCTAssertEqual(roi.width, Int((40 / g.scale).rounded()))
        XCTAssertEqual(Double(roi.x + roi.width / 2), 960, accuracy: 1)
        XCTAssertEqual(Double(roi.y + roi.height / 2), 540, accuracy: 1)
    }

    func testZoomDoesNotChangeNormalizedMapping() {
        // videoZoomFactor crops the sensor identically for preview and data
        // output, so the normalized mapping is zoom-independent by construction.
        let g = PreviewGeometry(layerSize: S(width: 400, height: 220), bufferSize: S(width: 1920, height: 1080))
        let p = g.devicePoint(fromLayerPoint: P(x: 123, y: 45))
        XCTAssertEqual(g.layerPoint(fromDevicePoint: p).x, 123, accuracy: 1e-9)
    }
}

final class LumaSamplerTests: XCTestCase {
    func testMeasuresROIWithStrideAndRing() {
        let width = 64, height = 48, stride = 80
        var buffer = [UInt8](repeating: 20, count: stride * height)
        for y in 20..<30 { for x in 30..<40 { buffer[y * stride + x] = 255 } }
        for x in width..<stride { for y in 0..<height { buffer[y * stride + x] = 200 } } // padding must be ignored
        let measurement = buffer.withUnsafeBytes { raw in
            LumaSampler.measure(base: raw.baseAddress!, width: width, height: height, bytesPerRow: stride,
                                roi: PixelRect(x: 30, y: 20, width: 10, height: 10), ringWidth: 6, ringGap: 2, range: .full, backgroundStride: 1)
        }
        XCTAssertEqual(measurement?.roiLuma ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(measurement?.clippedFraction ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(measurement?.backgroundLuma ?? 0, 20.0 / 255.0, accuracy: 1e-9)
    }

    func testVideoRangeNormalization() {
        XCTAssertEqual(LumaRange.video.normalize(16), 0)
        XCTAssertEqual(LumaRange.video.normalize(235), 1)
        XCTAssertEqual(LumaRange.full.normalize(255), 1)
    }

    func testROIOutsideBufferIsRejected() {
        let buffer = [UInt8](repeating: 0, count: 16)
        let measurement = buffer.withUnsafeBytes {
            LumaSampler.measure(base: $0.baseAddress!, width: 4, height: 4, bytesPerRow: 4,
                                roi: PixelRect(x: 10, y: 10, width: 2, height: 2), ringWidth: 1, ringGap: 0, range: .full)
        }
        XCTAssertNil(measurement)
    }
}

final class ExportTests: XCTestCase {
    func testCSVEscaping() {
        XCTAssertEqual(CSV.escape("plain"), "plain")
        XCTAssertEqual(CSV.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(CSV.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(CSV.escape("line\nbreak"), "\"line\nbreak\"")
        XCTAssertEqual(CSV.document(header: ["a", "b"], rows: [[nil, "x,y"]]), "a,b\r\n,\"x,y\"\r\n")
        XCTAssertEqual(CSV.formatNumber(0.5), "0.5")
        XCTAssertEqual(CSV.formatNumber(3), "3")
    }

    func testJSONNullsAreExplicit() {
        let value: JSONValue = .object([("missing", .num(nil)), ("nan", .num(.nan)), ("zero", .num(0))])
        XCTAssertEqual(value.serialized(pretty: false), "{\"missing\":null,\"nan\":null,\"zero\":0}")
        let metric = Metric.ratio("x", numerator: 0, denominator: 0, method: "m")
        XCTAssertNil(metric.value)
        XCTAssertTrue(metric.json.serialized(pretty: false).contains("\"value\":null"))
        XCTAssertTrue(metric.json.serialized(pretty: false).contains("denominator is zero"))
    }

    func testIncompleteReceiverRunStillExportsAllFiles() throws {
        let config = TestConfiguration(testID: "INC", seed: 2, symbolRate: 10, lineCode: .nrz, pattern: .framed, durationSeconds: 60, payloadLength: 8)
        var camera = SyntheticCamera()
        camera.blocked = true
        let (record, _, plan) = try runReceiver(configuration: config, camera: camera)
        let context = ExportContext(sessionID: UUID(), appVersion: "test", appBuild: "0", deviceModel: "synthetic",
                                    systemName: "test", systemVersion: "0", startedAt: Date(timeIntervalSince1970: 0),
                                    endedAt: Date(timeIntervalSince1970: 10), distanceNote: "", ambientNote: "",
                                    thermalAtStart: "nominal", thermalAtEnd: "nominal", interruption: nil,
                                    stopReason: "user_stop", camera: nil)
        let bundle = BenchmarkExport.receiver(record: record, plan: plan, context: context, outcome: "stopped")
        let names = bundle.files.map(\.name)
        XCTAssertEqual(Set(names), ["manifest.json", "benchmark_results.json", "raw_signal.csv", "decoded_bits.csv", "packet_results.csv"])
        let packets = String(decoding: bundle.files.first { $0.name == "packet_results.csv" }!.data, as: UTF8.self)
        XCTAssertTrue(packets.hasPrefix(BenchmarkExport.packetHeader.joined(separator: ",")))
        XCTAssertEqual(packets.components(separatedBy: ",missing,").count - 1, plan.plannedPacketCount)
        let results = String(decoding: bundle.files.first { $0.name == "benchmark_results.json" }!.data, as: UTF8.self)
        XCTAssertTrue(results.contains("\"acquisition_sync_time_pts_s\": null"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = try BenchmarkExport.write(bundle, into: directory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 5)
        try? FileManager.default.removeItem(at: directory)
    }

    func testTransmitterExportHasNoReceiverMetrics() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        let plan = try ReferencePlan(configuration: TestConfiguration(testID: "TXE", symbolRate: 10, pattern: .alternating, durationSeconds: 15))
        let record = TransmitEngine(plan: plan, driver: torch, clock: clock, thermalProvider: { .nominal }).run()
        let context = ExportContext(sessionID: UUID(), appVersion: "t", appBuild: "0", deviceModel: "m", systemName: "s",
                                    systemVersion: "0", startedAt: Date(), endedAt: Date(), distanceNote: "20 cm",
                                    ambientNote: "dark", thermalAtStart: "nominal", thermalAtEnd: "nominal",
                                    interruption: nil, stopReason: nil, camera: nil)
        let bundle = BenchmarkExport.transmitter(record: record, context: context)
        XCTAssertEqual(bundle.outcome, "emission complete — delivery unknown")
        let results = String(decoding: bundle.files.first { $0.name == "benchmark_results.json" }!.data, as: UTF8.self)
        XCTAssertFalse(results.contains("packet_error_rate"))
        XCTAssertTrue(results.contains("\"receiver\": null"))
        let log = String(decoding: bundle.files.first { $0.name == "transmitter_log.csv" }!.data, as: UTF8.self)
        XCTAssertEqual(log.components(separatedBy: "\r\n").filter { $0.contains(",symbol,") }.count, plan.symbols.count)
    }
}
