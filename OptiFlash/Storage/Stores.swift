import Foundation
import OptiFlashCore

enum AppPaths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("OptiFlash", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static var sessions: URL {
        let url = root.appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static var eventLog: URL { root.appendingPathComponent("events.jsonl") }
    static var exports: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OptiFlashExports", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Persistent metadata for one real benchmark session (stored beside its export files).
struct SessionSummary: Codable, Identifiable, Equatable {
    struct Line: Codable, Equatable { let label: String; let value: String }
    let id: UUID
    let role: String
    let configuration: TestConfiguration
    let startedAt: Date
    let endedAt: Date
    let outcome: String
    let lines: [Line]
    let folderName: String
    let files: [String]
    var starred: Bool
    let distanceNote: String
    let ambientNote: String

    var isTransmitter: Bool { role == TestRole.transmitter.rawValue }
}

/// Local archive of real sessions. No seeded content.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [SessionSummary] = []
    private static let metadataName = "session.json"

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: AppPaths.sessions, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        sessions = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.metadataName)) else { return nil }
            return try? decoder.decode(SessionSummary.self, from: data)
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    func folder(for summary: SessionSummary) -> URL {
        AppPaths.sessions.appendingPathComponent(summary.folderName, isDirectory: true)
    }

    func fileURLs(for summary: SessionSummary) -> [URL] {
        summary.files.map { folder(for: summary).appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Writes export files atomically off the main actor, then the metadata.
    func save(bundle: ExportBundle, summary: SessionSummary) async throws {
        let directory = AppPaths.sessions
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = try encoder.encode(summary)
        let metadataName = Self.metadataName
        try await Task.detached(priority: .utility) {
            let folder = try BenchmarkExport.write(bundle, into: directory)
            try metadata.write(to: folder.appendingPathComponent(metadataName), options: .atomic)
        }.value
        sessions.insert(summary, at: 0)
    }

    func toggleStar(_ summary: SessionSummary) {
        guard let index = sessions.firstIndex(where: { $0.id == summary.id }) else { return }
        sessions[index].starred.toggle()
        persist(sessions[index])
    }

    func delete(_ summary: SessionSummary) {
        try? FileManager.default.removeItem(at: folder(for: summary))
        sessions.removeAll { $0.id == summary.id }
    }

    func deleteAll() {
        for summary in sessions { try? FileManager.default.removeItem(at: folder(for: summary)) }
        sessions.removeAll()
    }

    private func persist(_ summary: SessionSummary) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(summary) else { return }
        try? data.write(to: folder(for: summary).appendingPathComponent(Self.metadataName), options: .atomic)
    }

    var storageBytes: Int64 {
        directorySize(AppPaths.root)
    }

    private func directorySize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}

/// Diagnostic event log (local JSON lines). Real events only; no message bodies.
struct LogEvent: Codable, Identifiable, Equatable {
    enum Category: String, Codable, CaseIterable { case tx = "TX", rx = "RX", test = "TEST", system = "SYSTEM" }
    enum Severity: String, Codable { case info, success, warning, error }
    let id: UUID
    let date: Date
    let monotonicNanoseconds: UInt64
    let category: Category
    let severity: Severity
    let message: String
    let sessionID: UUID?
    let details: [String: String]
}

@MainActor
final class EventLog: ObservableObject {
    @Published private(set) var events: [LogEvent] = []
    private let maxEvents = 5000
    private let ioQueue = DispatchQueue(label: "OptiFlash.eventlog", qos: .utility)

    init() { load() }

    private func load() {
        guard let data = try? Data(contentsOf: AppPaths.eventLog) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        events = lines.compactMap { try? decoder.decode(LogEvent.self, from: Data($0.utf8)) }.reversed()
    }

    func add(_ category: LogEvent.Category, _ severity: LogEvent.Severity, _ message: String,
             session: UUID? = nil, details: [String: String] = [:]) {
        let event = LogEvent(id: UUID(), date: Date(), monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                             category: category, severity: severity, message: message, sessionID: session, details: details)
        events.insert(event, at: 0)
        let trimmed = events.count > maxEvents
        if trimmed { events.removeLast(events.count - maxEvents) }
        let snapshot = trimmed ? Array(events.reversed()) : nil
        let url = AppPaths.eventLog
        ioQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let snapshot {
                let body = snapshot.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
                try? Data(body.utf8).write(to: url, options: .atomic)
                return
            }
            guard let data = try? encoder.encode(event) else { return }
            let line = data + Data("\n".utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: url, options: .atomic)
            }
        }
    }

    func clear() {
        events.removeAll()
        let url = AppPaths.eventLog
        ioQueue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Writes the log as CSV + JSONL into a temporary export folder for sharing.
    func exportFiles() -> [URL] {
        let folder = AppPaths.exports.appendingPathComponent("logs-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        let rows: [[String?]] = events.reversed().map { event in
            [iso.string(from: event.date), String(event.monotonicNanoseconds), event.category.rawValue, event.severity.rawValue,
             event.message, event.sessionID?.uuidString,
             event.details.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")]
        }
        let csv = CSV.document(header: ["utc", "monotonic_ns", "category", "severity", "message", "session_id", "details"], rows: rows)
        let csvURL = folder.appendingPathComponent("event_log.csv")
        try? Data(csv.utf8).write(to: csvURL, options: .atomic)
        return [csvURL]
    }
}

/// User preferences limited to implemented controls.
@MainActor
final class SettingsStore: ObservableObject {
    private let defaults: UserDefaults

    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "haptics") } }
    @Published var defaultTorchLevel: Double { didSet { defaults.set(defaultTorchLevel, forKey: "torchLevel") } }
    @Published var manualThreshold: Bool { didSet { defaults.set(manualThreshold, forKey: "manualThreshold") } }
    @Published var manualThresholdLevel: Double { didSet { defaults.set(manualThresholdLevel, forKey: "manualThresholdLevel") } }
    @Published var preferredFPS: Double { didSet { defaults.set(preferredFPS, forKey: "preferredFPS") } }
    @Published var exposureChoice: ExposureChoice { didSet { defaults.set(exposureChoice.rawValue, forKey: "exposureChoice") } }
    let unitID: String

    static let torchLevels: [Double] = [0.02, 0.05, 0.10, 0.25, 0.50, 1.0]

    init() {
        let defaults = UserDefaults.standard
        self.defaults = defaults
        defaults.register(defaults: ["haptics": true, "torchLevel": 0.05, "manualThreshold": false,
                                     "manualThresholdLevel": 0.5, "preferredFPS": 0.0,
                                     "exposureChoice": ExposureChoice.auto.rawValue])
        hapticsEnabled = defaults.bool(forKey: "haptics")
        defaultTorchLevel = defaults.double(forKey: "torchLevel")
        manualThreshold = defaults.bool(forKey: "manualThreshold")
        manualThresholdLevel = defaults.double(forKey: "manualThresholdLevel")
        preferredFPS = defaults.double(forKey: "preferredFPS")
        exposureChoice = ExposureChoice(rawValue: defaults.string(forKey: "exposureChoice") ?? "") ?? .auto
        if let existing = defaults.string(forKey: "unitID") {
            unitID = existing
        } else {
            let generated = String(format: "%04ld", Int.random(in: 0...9999))
            defaults.set(generated, forKey: "unitID")
            unitID = generated
        }
    }

    var thresholdMode: ThresholdMode {
        manualThreshold ? .manual(level: manualThresholdLevel) : .automatic
    }

    func load<T: Codable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func store<T: Codable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
