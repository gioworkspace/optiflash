import Foundation

/// Tiny grayscale image sent over light: width × height pixels, each a gray
/// level index 0..<(1 << bitsPerPixel), row-major, packed MSB first.
public struct TinyImage: Equatable, Sendable {
    public static let supportedSizes = [16, 24, 32]
    public static let supportedBitsPerPixel = [1, 2, 4]
    public let width: Int
    public let height: Int
    public let bitsPerPixel: Int
    public let levels: [UInt8]

    public var levelCount: Int { 1 << bitsPerPixel }
    public var packedByteCount: Int { (width * height * bitsPerPixel + 7) / 8 }

    public init?(width: Int, height: Int, bitsPerPixel: Int, levels: [UInt8]) {
        guard (1...64).contains(width), (1...64).contains(height), Self.supportedBitsPerPixel.contains(bitsPerPixel),
              levels.count == width * height, levels.allSatisfy({ Int($0) < (1 << bitsPerPixel) }) else { return nil }
        self.width = width
        self.height = height
        self.bitsPerPixel = bitsPerPixel
        self.levels = levels
    }

    /// Gray value 0 (black) ... 1 (white) for a level index.
    public static func gray(level: UInt8, bitsPerPixel: Int) -> Double {
        let maxLevel = Double((1 << bitsPerPixel) - 1)
        return maxLevel > 0 ? Double(level) / maxLevel : 0
    }

    /// Quantises luminance (0 = black ... 1 = white, row-major) with
    /// Floyd–Steinberg error diffusion. Deterministic; no invented detail.
    public static func quantize(luma: [Double], width: Int, height: Int, bitsPerPixel: Int) -> TinyImage? {
        guard luma.count == width * height, supportedBitsPerPixel.contains(bitsPerPixel) else { return nil }
        let maxLevel = Double((1 << bitsPerPixel) - 1)
        var work = luma.map { min(max($0, 0), 1) }
        var out = [UInt8](repeating: 0, count: luma.count)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let value = min(max(work[i], 0), 1)
                let level = (value * maxLevel).rounded()
                out[i] = UInt8(level)
                let error = value - level / maxLevel
                func spread(_ dx: Int, _ dy: Int, _ weight: Double) {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < width, ny < height else { return }
                    work[ny * width + nx] += error * weight
                }
                spread(1, 0, 7.0 / 16)
                spread(-1, 1, 3.0 / 16)
                spread(0, 1, 5.0 / 16)
                spread(1, 1, 1.0 / 16)
            }
        }
        return TinyImage(width: width, height: height, bitsPerPixel: bitsPerPixel, levels: out)
    }

    public func packed() -> [UInt8] {
        var bits: [Bool] = []
        bits.reserveCapacity(levels.count * bitsPerPixel)
        for level in levels {
            for shift in stride(from: bitsPerPixel - 1, through: 0, by: -1) {
                bits.append((level >> UInt8(shift)) & 1 == 1)
            }
        }
        while bits.count % 8 != 0 { bits.append(false) }
        return Bits.bytes(fromMSBFirst: bits) ?? []
    }

    /// Pixel levels from packed bytes; a pixel is nil when any of its bits
    /// lies in a byte that has not been received.
    public static func unpack(bytes: [UInt8?], width: Int, height: Int, bitsPerPixel: Int) -> [UInt8?] {
        (0..<(width * height)).map { pixel in
            var value: UInt8 = 0
            for b in 0..<bitsPerPixel {
                let bit = pixel * bitsPerPixel + b
                let byteIndex = bit / 8
                guard byteIndex < bytes.count, let byte = bytes[byteIndex] else { return nil }
                let on = (byte >> UInt8(7 - bit % 8)) & 1 == 1
                value = value << 1 | (on ? 1 : 0)
            }
            return value
        }
    }
}

/// What a light message carries. Serialized as one kind byte followed by the
/// body, then split across message frames (type 2), 32 bytes per frame.
public enum OpticalContent: Equatable, Sendable {
    case text(String)
    case image(TinyImage)

    public static let textKind: UInt8 = 0x01
    public static let imageKind: UInt8 = 0x02
    public static let imageHeaderBytes = 4 // kind, width, height, bitsPerPixel
    /// Receiver bound checked before reassembly (2 KiB).
    public static let maxPackets = 64
    public static var maxBytes: Int { maxPackets * BenchmarkFrame.maxPayloadLength }

    public func serialized() -> [UInt8] {
        switch self {
        case .text(let string):
            return [Self.textKind] + Array(string.utf8)
        case .image(let image):
            return [Self.imageKind, UInt8(image.width), UInt8(image.height), UInt8(image.bitsPerPixel)] + image.packed()
        }
    }

    /// Strict decode of a complete, CRC-verified byte stream.
    public static func decode(_ bytes: [UInt8]) -> OpticalContent? {
        guard let kind = bytes.first else { return nil }
        switch kind {
        case textKind:
            return String(bytes: bytes.dropFirst(), encoding: .utf8).map { .text($0) }
        case imageKind:
            guard bytes.count >= imageHeaderBytes else { return nil }
            let width = Int(bytes[1]), height = Int(bytes[2]), bpp = Int(bytes[3])
            guard TinyImage.supportedBitsPerPixel.contains(bpp), (1...64).contains(width), (1...64).contains(height) else { return nil }
            let expected = (width * height * bpp + 7) / 8
            let body = Array(bytes.dropFirst(imageHeaderBytes))
            guard body.count == expected else { return nil }
            let levels = TinyImage.unpack(bytes: body.map { Optional($0) }, width: width, height: height, bitsPerPixel: bpp)
            return TinyImage(width: width, height: height, bitsPerPixel: bpp, levels: levels.map { $0 ?? 0 }).map { .image($0) }
        default:
            return nil
        }
    }
}

/// Exact schedule size for a message: acquisition + per frame (preamble +
/// line-coded frame) + final guard. Nothing is estimated or padded.
public struct MessageEstimate: Equatable, Sendable {
    public let contentBytes: Int
    public let packets: Int
    public let symbols: Int
    public let seconds: Double

    public init(contentBytes: Int, symbolRate: Int, lineCode: LineCode) {
        self.contentBytes = contentBytes
        let chunk = BenchmarkFrame.maxPayloadLength
        packets = (contentBytes + chunk - 1) / chunk
        var symbols = Wire.fixedTrialOverheadSymbols
        var remaining = contentBytes
        for _ in 0..<packets {
            let length = min(chunk, remaining)
            remaining -= length
            symbols += Wire.packetPreambleSymbolCount + (BenchmarkFrame.overheadBytes + length) * 8 * lineCode.symbolsPerBit
        }
        self.symbols = symbols
        seconds = Double(symbols) / Double(max(symbolRate, 1))
    }

    /// Light messages may flash for up to 6 minutes (user decision 2026-12-12;
    /// benchmark trials keep the 120 s cap). The thermal guard still stops
    /// any session early if the phone reports serious heat.
    public static let maximumSeconds = 360
    public var fitsSafetyLimit: Bool { seconds <= Double(Self.maximumSeconds) }
}

public enum MessageError: Error, Equatable, CustomStringConvertible {
    case empty
    case tooLarge(bytes: Int)
    case tooLong(seconds: Double)

    public var description: String {
        switch self {
        case .empty: return "Nothing to send."
        case .tooLarge(let bytes): return "Message is \(bytes) bytes; the limit is \(OpticalContent.maxBytes)."
        case .tooLong(let seconds):
            return String(format: "Sending would keep the flash running for %.0f s; the safety limit is %d s. Shorten it or choose a faster rate.", seconds, MessageEstimate.maximumSeconds)
        }
    }
}

extension ReferencePlan {
    /// Transmit schedule for a light message. The configuration it carries is
    /// only used for rate, torch level and the run timeout.
    public init(content: OpticalContent, messageID: UInt16, symbolRate: Int, lineCode: LineCode, torchLevel: Double) throws {
        let bytes = content.serialized()
        guard bytes.count > 1 else { throw MessageError.empty }
        guard bytes.count <= OpticalContent.maxBytes else { throw MessageError.tooLarge(bytes: bytes.count) }
        let estimate = MessageEstimate(contentBytes: bytes.count, symbolRate: symbolRate, lineCode: lineCode)
        guard estimate.fitsSafetyLimit else { throw MessageError.tooLong(seconds: estimate.seconds) }
        var frames: [BenchmarkFrame] = []
        let chunk = BenchmarkFrame.maxPayloadLength
        for (index, start) in stride(from: 0, to: bytes.count, by: chunk).enumerated() {
            let slice = Array(bytes[start..<min(start + chunk, bytes.count)])
            frames.append(try BenchmarkFrame(sessionTag: messageID, sequence: UInt16(index), totalPackets: UInt16(estimate.packets),
                                             payload: slice, type: BenchmarkFrame.messageType))
        }
        var symbols = Wire.acquisition
        var segments = Array(repeating: ScheduleSegment.acquisition, count: symbols.count)
        for (index, frame) in frames.enumerated() {
            symbols += Wire.packetPreamble
            segments += Array(repeating: .packetPreamble(packet: index), count: Wire.packetPreambleSymbolCount)
            let body = lineCode.encode(Bits.msbFirst(Wire.whitenMessage(frame.serialized())))
            symbols += body
            segments += Array(repeating: .packetBody(packet: index), count: body.count)
        }
        symbols += Array(repeating: false, count: Wire.finalGuardSymbols)
        segments += Array(repeating: .finalGuard, count: Wire.finalGuardSymbols)
        let configuration = TestConfiguration(testID: String(format: "MSG%04X", messageID), seed: 1, symbolRate: symbolRate,
                                              lineCode: lineCode, pattern: .framed,
                                              durationSeconds: Int(estimate.seconds.rounded(.up)) + 1,
                                              payloadLength: chunk, torchLevel: torchLevel)
        self.init(configuration: configuration, symbols: symbols, segments: segments, symbolBudget: symbols.count,
                  rawDataSymbols: [], rawDataBits: [], frames: frames)
    }
}

/// Reassembles one message from CRC-valid frames. Only verified bytes are
/// used; missing parts stay missing (nothing is guessed or filled in).
public struct MessageAssembler: Equatable, Sendable {
    public private(set) var messageID: UInt16?
    public private(set) var totalPackets = 0
    public private(set) var parts: [Int: [UInt8]] = [:]
    public private(set) var crcFailures = 0
    public private(set) var erasures = 0
    public private(set) var duplicates = 0
    public private(set) var lastPacketTime: Double?

    public init() {}

    public var receivedPackets: Int { parts.count }
    public var isComplete: Bool { totalPackets > 0 && parts.count == totalPackets }

    /// Returns true when the observation changed the message.
    @discardableResult
    public mutating func add(_ observation: PacketObservation) -> Bool {
        guard observation.frameType == BenchmarkFrame.messageType else { return false }
        switch observation.status {
        case .crcFailed: crcFailures += 1; return true
        case .erasure, .incomplete: erasures += 1; return true
        case .valid: break
        }
        guard let payload = observation.payload, observation.totalPackets > 0,
              observation.totalPackets <= OpticalContent.maxPackets,
              observation.sequence >= 0, observation.sequence < observation.totalPackets else { return false }
        if messageID != observation.sessionTag || totalPackets != observation.totalPackets {
            // A different message started: begin again with it.
            self = MessageAssembler()
            messageID = observation.sessionTag
            totalPackets = observation.totalPackets
        }
        lastPacketTime = observation.time
        if parts[observation.sequence] != nil { duplicates += 1; return false }
        parts[observation.sequence] = payload
        return true
    }

    /// Complete content, only when every part arrived with a valid CRC.
    public var content: OpticalContent? {
        guard isComplete else { return nil }
        return OpticalContent.decode((0..<totalPackets).flatMap { parts[$0]! })
    }

    /// Byte stream so far, nil where a part is still missing (32-byte parts).
    public var partialBytes: [UInt8?] {
        guard totalPackets > 0 else { return [] }
        var bytes: [UInt8?] = []
        for index in 0..<totalPackets {
            if let part = parts[index] {
                bytes += part.map { Optional($0) }
            } else {
                // Only the last part may be shorter; unknown length counts as a full part.
                bytes += Array(repeating: nil, count: BenchmarkFrame.maxPayloadLength)
            }
        }
        return bytes
    }

    public var kind: UInt8? { parts[0]?.first }

    /// Text received so far; missing parts are shown as a visible gap marker.
    public var partialText: String? {
        guard kind == OpticalContent.textKind || (kind == nil && totalPackets > 0) else { return nil }
        var text = ""
        for index in 0..<totalPackets {
            if var part = parts[index] {
                if index == 0 { part.removeFirst() }
                text += String(decoding: part, as: UTF8.self)
            } else {
                text += " [missing part \(index + 1)] "
            }
        }
        return text
    }

    /// Image pixels received so far (nil = not yet received). Needs part 1,
    /// which carries the image size.
    public var partialImage: (width: Int, height: Int, bitsPerPixel: Int, levels: [UInt8?])? {
        guard kind == OpticalContent.imageKind, let first = parts[0], first.count >= OpticalContent.imageHeaderBytes else { return nil }
        let width = Int(first[1]), height = Int(first[2]), bpp = Int(first[3])
        guard TinyImage.supportedBitsPerPixel.contains(bpp), (1...64).contains(width), (1...64).contains(height) else { return nil }
        let body = Array(partialBytes.dropFirst(OpticalContent.imageHeaderBytes))
        return (width, height, bpp, TinyImage.unpack(bytes: body, width: width, height: height, bitsPerPixel: bpp))
    }
}
