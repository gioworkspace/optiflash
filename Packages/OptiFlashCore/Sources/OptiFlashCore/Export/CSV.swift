import Foundation

/// RFC 4180 CSV with UTF-8, CRLF line endings, header row and
/// locale-independent number formatting. nil fields are empty.
public enum CSV {
    public static func escape(_ field: String) -> String {
        if field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    /// Shortest round-trip decimal from Swift's description: never localized.
    public static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return value.description
    }

    public static func field(_ value: Double?) -> String? {
        guard let value, value.isFinite else { return nil }
        return formatNumber(value)
    }

    public static func field(_ value: Int?) -> String? { value.map { String($0) } }
    public static func field(_ value: UInt64?) -> String? { value.map { String($0) } }
    public static func field(_ value: Int64?) -> String? { value.map { String($0) } }
    public static func field(_ value: Bool?) -> String? { value.map { $0 ? "true" : "false" } }

    public static func document(header: [String], rows: [[String?]]) -> String {
        var out = header.map(escape).joined(separator: ",") + "\r\n"
        for row in rows {
            out += row.map { escape($0 ?? "") }.joined(separator: ",") + "\r\n"
        }
        return out
    }
}
