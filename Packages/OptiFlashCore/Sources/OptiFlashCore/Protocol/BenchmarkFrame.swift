import Foundation

public enum FrameError: Error, Equatable, CustomStringConvertible {
    case tooShort
    case badVersion(UInt8)
    case badType(UInt8)
    case badPayloadLength(Int)
    case badSequence(sequence: Int, total: Int)
    case lengthMismatch(expected: Int, actual: Int)
    case crcMismatch(expected: UInt16, actual: UInt16)

    public var description: String {
        switch self {
        case .tooShort: return "frame too short"
        case .badVersion(let v): return "unsupported version \(v)"
        case .badType(let t): return "unsupported type \(t)"
        case .badPayloadLength(let n): return "payload length \(n) outside 1...\(BenchmarkFrame.maxPayloadLength)"
        case .badSequence(let s, let t): return "sequence \(s) not below total \(t)"
        case .lengthMismatch(let e, let a): return "length mismatch (expected \(e) bytes, got \(a))"
        case .crcMismatch(let e, let a): return String(format: "CRC mismatch (frame %04X, computed %04X)", e, a)
        }
    }
}

/// Benchmark frame v1, big endian:
/// version u8=1, type u8=1, sessionTag u16, sequence u16, totalPackets u16,
/// payloadLength u8, payload (1...32), CRC16 u16 over all preceding bytes.
public struct BenchmarkFrame: Equatable, Sendable {
    public static let version: UInt8 = 1
    public static let benchmarkType: UInt8 = 1
    /// Text message frame: same layout; sessionTag carries a per-message ID and
    /// the payload is a slice of the message's UTF-8 bytes.
    public static let messageType: UInt8 = 2
    public static let supportedTypes: Set<UInt8> = [benchmarkType, messageType]
    public static let headerLength = 9
    public static let crcLength = 2
    public static let maxPayloadLength = 32
    public static var overheadBytes: Int { headerLength + crcLength }

    public struct Header: Equatable, Sendable {
        public let version: UInt8
        public let type: UInt8
        public let sessionTag: UInt16
        public let sequence: UInt16
        public let totalPackets: UInt16
        public let payloadLength: Int
    }

    public let type: UInt8
    public let sessionTag: UInt16
    public let sequence: UInt16
    public let totalPackets: UInt16
    public let payload: [UInt8]

    public init(sessionTag: UInt16, sequence: UInt16, totalPackets: UInt16, payload: [UInt8],
                type: UInt8 = BenchmarkFrame.benchmarkType) throws {
        guard Self.supportedTypes.contains(type) else { throw FrameError.badType(type) }
        guard (1...Self.maxPayloadLength).contains(payload.count) else {
            throw FrameError.badPayloadLength(payload.count)
        }
        guard sequence < totalPackets else {
            throw FrameError.badSequence(sequence: Int(sequence), total: Int(totalPackets))
        }
        self.type = type
        self.sessionTag = sessionTag
        self.sequence = sequence
        self.totalPackets = totalPackets
        self.payload = payload
    }

    public func serialized() -> [UInt8] {
        var bytes: [UInt8] = [
            Self.version, type,
            UInt8(sessionTag >> 8), UInt8(sessionTag & 0xFF),
            UInt8(sequence >> 8), UInt8(sequence & 0xFF),
            UInt8(totalPackets >> 8), UInt8(totalPackets & 0xFF),
            UInt8(payload.count)
        ]
        bytes.append(contentsOf: payload)
        let crc = CRC16.ccittFalse(bytes)
        bytes.append(UInt8(crc >> 8))
        bytes.append(UInt8(crc & 0xFF))
        return bytes
    }

    /// Validates the 9 header bytes only (bounds checked before any allocation).
    public static func parseHeader(_ bytes: [UInt8]) throws -> Header {
        guard bytes.count >= headerLength else { throw FrameError.tooShort }
        let version = bytes[0]
        let type = bytes[1]
        guard version == Self.version else { throw FrameError.badVersion(version) }
        guard supportedTypes.contains(type) else { throw FrameError.badType(type) }
        let tag = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let sequence = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        let total = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let length = Int(bytes[8])
        guard (1...maxPayloadLength).contains(length) else { throw FrameError.badPayloadLength(length) }
        guard sequence < total else { throw FrameError.badSequence(sequence: Int(sequence), total: Int(total)) }
        return Header(version: version, type: type, sessionTag: tag, sequence: sequence,
                      totalPackets: total, payloadLength: length)
    }

    public static func parse(_ bytes: [UInt8]) throws -> BenchmarkFrame {
        guard bytes.count >= headerLength + 1 + crcLength else { throw FrameError.tooShort }
        let header = try parseHeader(bytes)
        let expected = overheadBytes + header.payloadLength
        guard bytes.count == expected else { throw FrameError.lengthMismatch(expected: expected, actual: bytes.count) }
        let body = Array(bytes[0..<(bytes.count - crcLength)])
        let stored = UInt16(bytes[bytes.count - 2]) << 8 | UInt16(bytes[bytes.count - 1])
        let computed = CRC16.ccittFalse(body)
        guard stored == computed else { throw FrameError.crcMismatch(expected: stored, actual: computed) }
        return try BenchmarkFrame(sessionTag: header.sessionTag, sequence: header.sequence,
                                  totalPackets: header.totalPackets,
                                  payload: Array(bytes[headerLength..<(headerLength + header.payloadLength)]),
                                  type: header.type)
    }
}
