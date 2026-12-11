import Foundation

public enum TestPattern: String, Codable, CaseIterable, Sendable {
    case alternating
    case longRuns = "long_runs"
    case prbs
    case framed

    public var isRaw: Bool { self != .framed }
    /// Alternating and long-run patterns are physical symbols (line code N/A).
    public var usesLineCode: Bool { self == .prbs || self == .framed }

    public var displayName: String {
        switch self {
        case .alternating: return "Alternating"
        case .longRuns: return "Long runs"
        case .prbs: return "PRBS"
        case .framed: return "Framed PRBS"
        }
    }
}

public enum TestRole: String, Codable, CaseIterable, Sendable {
    case transmitter = "TX"
    case receiver = "RX"
}

public struct ConfigurationIssue: Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Matched manually on both phones before a trial. The receiver may know the
/// structure (rate, line code, counts, tag) but never the payload.
public struct TestConfiguration: Codable, Equatable, Sendable {
    public static let supportedRates: [Int] = [4, 10, 20, 40, 60, 100]
    public static let supportedDurations: [Int] = [15, 30, 60, 120]
    public static let supportedPayloadLengths: [Int] = [8, 16, 32]
    public static let maximumDurationSeconds = 120
    public static let minimumTorchLevel = 0.01

    public var testID: String
    public var seed: UInt32
    public var symbolRate: Int
    public var lineCode: LineCode
    public var pattern: TestPattern
    public var durationSeconds: Int
    public var payloadLength: Int
    /// Requested fixed torch level for every ON symbol (TX only). Not measured light.
    public var torchLevel: Double

    public init(testID: String = "T001", seed: UInt32 = 1, symbolRate: Int = 10,
                lineCode: LineCode = .nrz, pattern: TestPattern = .alternating,
                durationSeconds: Int = 15, payloadLength: Int = 16, torchLevel: Double = 0.1) {
        self.testID = testID
        self.seed = seed
        self.symbolRate = symbolRate
        self.lineCode = lineCode
        self.pattern = pattern
        self.durationSeconds = durationSeconds
        self.payloadLength = payloadLength
        self.torchLevel = torchLevel
    }

    /// 16-bit header tag derived from the manually matched test ID, so both
    /// phones compute the same tag without any non-optical exchange.
    public var sessionTag: UInt16 { CRC16.ccittFalse(Array(testID.utf8)) }

    public var symbolPeriodSeconds: Double { 1.0 / Double(symbolRate) }

    public var effectiveLineCode: LineCode? { pattern.usesLineCode ? lineCode : nil }

    public func framedFit() -> FramedFit? {
        guard pattern == .framed else { return nil }
        return try? FitCalculator.framed(rate: Double(symbolRate), seconds: Double(durationSeconds),
                                         payloadLength: payloadLength, lineCode: lineCode)
    }

    public func rawFit() -> RawFit? {
        guard pattern.isRaw else { return nil }
        return try? FitCalculator.raw(rate: Double(symbolRate), seconds: Double(durationSeconds),
                                      pattern: pattern, lineCode: lineCode)
    }

    public var scheduledSymbolCount: Int? {
        if let fit = framedFit() { return fit.scheduledSymbols }
        return rawFit()?.scheduledSymbols
    }

    public func validate(role: TestRole) -> [ConfigurationIssue] {
        var issues: [ConfigurationIssue] = []
        let id = testID.trimmingCharacters(in: .whitespaces)
        if id.isEmpty || id.count > 16 {
            issues.append(ConfigurationIssue("Test ID must be 1–16 characters."))
        } else if !id.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }) {
            issues.append(ConfigurationIssue("Test ID may only use A–Z, 0–9, - and _."))
        }
        if seed == 0 { issues.append(ConfigurationIssue("Seed must be a nonzero 32-bit value.")) }
        if !Self.supportedRates.contains(symbolRate) {
            issues.append(ConfigurationIssue("Unsupported symbol rate \(symbolRate)."))
        }
        if durationSeconds <= 0 || durationSeconds > Self.maximumDurationSeconds {
            issues.append(ConfigurationIssue("Duration must be 1–\(Self.maximumDurationSeconds) s."))
        }
        if pattern == .framed && !(1...BenchmarkFrame.maxPayloadLength).contains(payloadLength) {
            issues.append(ConfigurationIssue("Payload length must be 1–32 bytes."))
        }
        if role == .transmitter && !(torchLevel >= Self.minimumTorchLevel && torchLevel <= 1.0) {
            issues.append(ConfigurationIssue("Torch level must be between 0.01 and 1.0."))
        }
        if issues.isEmpty {
            if let fit = framedFit(), !fit.fits {
                issues.append(ConfigurationIssue("No complete packet fits: \(fit.symbolBudget) symbols available, \(Wire.fixedTrialOverheadSymbols) fixed + \(fit.symbolsPerPacket) per packet. Choose a longer duration, a higher rate or a smaller payload."))
            }
            if let fit = rawFit(), !fit.fits {
                issues.append(ConfigurationIssue("Duration too short: \(fit.symbolBudget) symbols available but calibration, sync and final guard need \(Wire.fixedTrialOverheadSymbols) plus data. Use a longer duration."))
            }
        }
        return issues
    }
}
