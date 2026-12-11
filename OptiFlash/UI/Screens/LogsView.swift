import OptiFlashCore
import SwiftUI

/// LOGS (reference 05): diagnostic events with real counters, filters,
/// detail and raw file access. No sample entries or generic success rate.
struct LogsView: View {
    enum Filter: Hashable { case all, tx, rx, test, errors }

    @EnvironmentObject private var events: EventLog
    @EnvironmentObject private var sessions: SessionStore
    @EnvironmentObject private var model: AppModel
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var selectedID: UUID?
    @State private var confirm: ConfirmRequest?
    @State private var rawSession: SessionSummary?
    @State private var rawEvent: LogEvent?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filtered: [LogEvent] {
        events.events.filter { event in
            switch filter {
            case .all: break
            case .tx: if event.category != .tx { return false }
            case .rx: if event.category != .rx { return false }
            case .test: if event.category != .test { return false }
            case .errors: if event.severity != .error && event.severity != .warning { return false }
            }
            return search.isEmpty || event.message.localizedCaseInsensitiveContains(search)
        }
    }

    private var selected: LogEvent? { filtered.first { $0.id == selectedID } ?? filtered.first }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                TitlePlate(title: "LOGS", systemImage: "doc.text")
                counters
                SegmentedSelector(options: [
                    .init(value: Filter.all, title: "ALL", systemImage: "doc.text"),
                    .init(value: Filter.tx, title: "TX", systemImage: "arrow.up"),
                    .init(value: Filter.rx, title: "RX", systemImage: "arrow.down"),
                    .init(value: Filter.test, title: "TEST", systemImage: nil),
                    .init(value: Filter.errors, title: "ISSUES", systemImage: "exclamationmark.triangle")
                ], selection: $filter, height: 46, fontSize: 12, accessibilityLabel: "Log filter")
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search logs…", text: $search).autocorrectionDisabled()
                }
                .foregroundStyle(OF.navyText)
                .padding(.horizontal, 14).frame(minHeight: 46)
                .background(MetalSurface(cornerRadius: 23, raised: false))
                if filtered.isEmpty {
                    Text(events.events.isEmpty ? "No events yet. Events are recorded when you use the app." : "No matching events.")
                        .font(.system(size: 15)).foregroundStyle(OF.displaySecondary)
                        .frame(maxWidth: .infinity).padding(24).navyPanel()
                } else {
                    table
                    if let event = selected { detail(event) }
                }
                actions
            }
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .confirmOverlay($confirm)
        .sheet(item: $rawSession) { summary in RawFilesSheet(summary: summary) }
        .sheet(item: $rawEvent) { event in RawEventSheet(event: event) }
    }

    private var counters: some View {
        let all = events.events
        return HStack(spacing: 0) {
            counter("TX", "arrow.up", all.filter { $0.category == .tx }.count)
            Divider().frame(height: 40).overlay(OF.displayText.opacity(0.3))
            counter("RX", "arrow.down", all.filter { $0.category == .rx }.count)
            Divider().frame(height: 40).overlay(OF.displayText.opacity(0.3))
            counter("WARNINGS", "exclamationmark.triangle", all.filter { $0.severity == .warning }.count)
            Divider().frame(height: 40).overlay(OF.displayText.opacity(0.3))
            counter("ERRORS", "xmark.octagon", all.filter { $0.severity == .error }.count)
        }
        .padding(.vertical, 12)
        .navyPanel(glow: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Event counts")
    }

    private func counter(_ title: String, _ icon: String, _ value: Int) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) { Image(systemName: icon); Text(title).font(.system(size: 12, weight: .medium)) }
            Text("\(value)").font(OF.mono(22, weight: .medium))
            Text("events").font(.system(size: 10)).opacity(0.7)
        }
        .foregroundStyle(OF.displayText)
        .frame(maxWidth: .infinity)
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack {
                Text("TIME").frame(width: 76, alignment: .leading)
                Text("TYPE").frame(width: 56, alignment: .leading)
                Text("EVENT")
                Spacer()
                Text("STATUS")
            }
            .font(.system(size: 12, weight: .medium)).tracking(1.2)
            .foregroundStyle(OF.displaySecondary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            ForEach(filtered.prefix(100)) { event in
                let isSelected = event.id == selected?.id
                Button {
                    withAnimation(reduceMotion ? nil : Motion.selection) { selectedID = event.id }
                } label: {
                    HStack(spacing: 6) {
                        Text(event.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                            .font(OF.mono(13)).frame(width: 76, alignment: .leading)
                        Text(event.category.rawValue).font(OF.mono(13)).frame(width: 56, alignment: .leading)
                        Text(event.message).font(.system(size: 13)).lineLimit(1)
                        Spacer(minLength: 4)
                        severityIcon(event.severity)
                    }
                    .foregroundStyle(OF.displayText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 10).fill(OF.buttonBottom.opacity(0.45))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(OF.cyan, lineWidth: 1))
                                .shadow(color: OF.cyan.opacity(0.5), radius: 4)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(6)
        .navyPanel()
    }

    private func severityIcon(_ severity: LogEvent.Severity) -> some View {
        let (name, color): (String, Color) = {
            switch severity {
            case .info: return ("info.circle", OF.displayText.opacity(0.8))
            case .success: return ("checkmark.circle.fill", OF.success)
            case .warning: return ("exclamationmark.triangle.fill", OF.warning)
            case .error: return ("xmark.circle.fill", OF.error)
            }
        }()
        return Image(systemName: name).foregroundStyle(color).font(.system(size: 18)).accessibilityLabel(severity.rawValue)
    }

    private func detail(_ event: LogEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(event.category.rawValue) LOG — ").font(.system(size: 16, weight: .medium)).tracking(1.5)
                + Text(event.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()).font(OF.mono(15))
                Spacer()
                Text(event.severity.rawValue.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .overlay(Capsule().stroke(OF.displayText.opacity(0.5)))
            }
            .foregroundStyle(OF.displayText)
            Divider().overlay(OF.displayText.opacity(0.2))
            Text(event.message).font(OF.mono(14)).foregroundStyle(OF.displayText).fixedSize(horizontal: false, vertical: true)
            ForEach(event.details.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(key).font(OF.mono(12)).foregroundStyle(OF.displaySecondary)
                    Spacer()
                    Text(event.details[key] ?? "").font(OF.mono(12)).foregroundStyle(OF.displayText)
                }
            }
            if let session = linkedSession(event) {
                Divider().overlay(OF.displayText.opacity(0.2))
                Label("\(session.role) \(session.configuration.testID) · \(session.outcome)", systemImage: "folder")
                    .font(.system(size: 13)).foregroundStyle(OF.displaySecondary)
            }
        }
        .padding(16)
        .navyPanel()
    }

    private func linkedSession(_ event: LogEvent) -> SessionSummary? {
        guard let id = event.sessionID else { return nil }
        return sessions.sessions.first { $0.id == id }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                if let event = selected { UIPasteboard.general.string = "\(event.date.formatted(.iso8601)) \(event.category.rawValue) \(event.severity.rawValue): \(event.message)" }
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(MetalKeyButtonStyle()).disabled(selected == nil)
                .accessibilityLabel("Copy event")
            Button { model.share(events.exportFiles()) } label: { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(MetalKeyButtonStyle()).disabled(events.events.isEmpty)
                .accessibilityLabel("Export log")
            Button {
                confirm = ConfirmRequest(title: "Clear all logs?", message: "Diagnostic events are removed. Session files in the Archive are kept.",
                                         confirmTitle: "Clear logs") { events.clear() }
            } label: { Image(systemName: "trash") }
                .buttonStyle(MetalKeyButtonStyle()).disabled(events.events.isEmpty)
                .accessibilityLabel("Clear logs")
            Rectangle().fill(OF.silverShadow).frame(width: 1, height: 40).accessibilityHidden(true)
            Button {
                guard let event = selected else { return }
                if let session = linkedSession(event) { rawSession = session } else { rawEvent = event }
            } label: {
                Label("VIEW RAW", systemImage: "chevron.left.forwardslash.chevron.right").font(.system(size: 16, weight: .semibold)).tracking(2)
            }
            .buttonStyle(NavyActionButtonStyle(height: 52))
            .disabled(selected == nil)
        }
    }
}

/// Lists a session's real export files with a plain-text preview and share.
struct RawFilesSheet: View {
    let summary: SessionSummary
    @EnvironmentObject private var sessions: SessionStore
    @State private var selectedFile: URL?
    @State private var preview = ""
    @State private var share: ShareItem?

    var body: some View {
        ZStack {
            IvoryBackground()
            VStack(spacing: 12) {
                TitlePlate(title: "RAW", systemImage: "chevron.left.forwardslash.chevron.right")
                let files = sessions.fileURLs(for: summary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(files, id: \.self) { url in
                            Button(url.lastPathComponent) { load(url) }
                                .font(OF.mono(13))
                                .buttonStyle(MetalKeyButtonStyle())
                        }
                    }
                }
                ScrollView([.vertical, .horizontal]) {
                    Text(preview.isEmpty ? "Select a file to preview its first lines." : preview)
                        .font(OF.mono(11)).foregroundStyle(OF.displayText)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .navyPanel()
                Button("SHARE ALL FILES") { share = ShareItem(urls: files) }
                    .buttonStyle(NavyActionButtonStyle(height: 50))
                    .disabled(files.isEmpty)
            }
            .padding(16)
        }
        .sheet(item: $share) { item in ShareSheet(urls: item.urls) }
    }

    private func load(_ url: URL) {
        selectedFile = url
        guard let handle = try? FileHandle(forReadingFrom: url) else { preview = "Unreadable file"; return }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 24_000)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(200)
        preview = lines.joined(separator: "\n") + (data.count >= 24_000 ? "\n… (preview truncated; share for the full file)" : "")
    }
}

struct RawEventSheet: View {
    let event: LogEvent
    var body: some View {
        ZStack {
            IvoryBackground()
            VStack(spacing: 12) {
                TitlePlate(title: "RAW", systemImage: "chevron.left.forwardslash.chevron.right")
                ScrollView {
                    Text(raw).font(OF.mono(12)).foregroundStyle(OF.displayText).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .navyPanel()
            }
            .padding(16)
        }
    }

    private var raw: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(event)).map { String(decoding: $0, as: UTF8.self) } ?? "Unavailable"
    }
}
