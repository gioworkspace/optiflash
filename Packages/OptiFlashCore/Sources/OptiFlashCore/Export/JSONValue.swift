import Foundation

/// Minimal ordered JSON model so exports have stable key order, explicit
/// nulls (never zero-as-missing) and locale-independent numbers.
public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case integer(Int64)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        lhs.serialized(pretty: false) == rhs.serialized(pretty: false)
    }

    public static func num(_ value: Double?) -> JSONValue {
        guard let value, value.isFinite else { return .null }
        return .number(value)
    }

    public static func int(_ value: Int?) -> JSONValue {
        guard let value else { return .null }
        return .integer(Int64(value))
    }

    public static func uint(_ value: UInt64?) -> JSONValue {
        guard let value else { return .null }
        return .string(String(value))
    }

    public static func str(_ value: String?) -> JSONValue {
        guard let value else { return .null }
        return .string(value)
    }

    public func serialized(pretty: Bool = true) -> String {
        var out = ""
        write(into: &out, indent: 0, pretty: pretty)
        if pretty { out += "\n" }
        return out
    }

    public var data: Data { Data(serialized().utf8) }

    private func write(into out: inout String, indent: Int, pretty: Bool) {
        let pad = pretty ? String(repeating: "  ", count: indent + 1) : ""
        let closePad = pretty ? String(repeating: "  ", count: indent) : ""
        let newline = pretty ? "\n" : ""
        let colon = pretty ? ": " : ":"
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let value): out += value.isFinite ? CSV.formatNumber(value) : "null"
        case .integer(let value): out += String(value)
        case .string(let value): out += Self.escape(value)
        case .array(let values):
            if values.isEmpty { out += "[]"; return }
            out += "[" + newline
            for (index, value) in values.enumerated() {
                out += pad
                value.write(into: &out, indent: indent + 1, pretty: pretty)
                if index < values.count - 1 { out += "," }
                out += newline
            }
            out += closePad + "]"
        case .object(let pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{" + newline
            for (index, pair) in pairs.enumerated() {
                out += pad + Self.escape(pair.0) + colon
                pair.1.write(into: &out, indent: indent + 1, pretty: pretty)
                if index < pairs.count - 1 { out += "," }
                out += newline
            }
            out += closePad + "}"
        }
    }

    static func escape(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

/// A metric with units, nullable value, optional numerator/denominator and method.
public struct Metric: Sendable {
    public let name: String
    public let units: String
    public let value: Double?
    public let numerator: Double?
    public let denominator: Double?
    public let method: String
    public let unavailableReason: String?

    public init(_ name: String, units: String, value: Double?, numerator: Double? = nil, denominator: Double? = nil,
                method: String, unavailableReason: String? = nil) {
        self.name = name
        self.units = units
        self.value = value
        self.numerator = numerator
        self.denominator = denominator
        self.method = method
        self.unavailableReason = value == nil ? (unavailableReason ?? "unavailable") : unavailableReason
    }

    public static func count(_ name: String, _ value: Int, method: String) -> Metric {
        Metric(name, units: "count", value: Double(value), method: method)
    }

    public static func ratio(_ name: String, numerator: Int, denominator: Int, method: String,
                             unavailableReason: String? = nil) -> Metric {
        guard denominator > 0 else {
            return Metric(name, units: "ratio", value: nil, numerator: Double(numerator), denominator: Double(denominator),
                          method: method, unavailableReason: unavailableReason ?? "denominator is zero")
        }
        return Metric(name, units: "ratio", value: Double(numerator) / Double(denominator),
                      numerator: Double(numerator), denominator: Double(denominator), method: method)
    }

    public static func unavailable(_ name: String, units: String, reason: String, method: String = "not computed") -> Metric {
        Metric(name, units: units, value: nil, method: method, unavailableReason: reason)
    }

    public var json: JSONValue {
        .object([
            ("units", .string(units)),
            ("value", .num(value)),
            ("numerator", .num(numerator)),
            ("denominator", .num(denominator)),
            ("method", .string(method)),
            ("unavailable_reason", .str(value == nil ? unavailableReason : nil))
        ])
    }
}

public extension Array where Element == Metric {
    var json: JSONValue { .object(map { ($0.name, $0.json) }) }
}
