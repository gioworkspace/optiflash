import OptiFlashCore
import SwiftUI

/// ARCHIVE (reference 04): actual local benchmark sessions only. Text/Image
/// items arrive in Phase 2. Replay loads a configuration and never starts it.
struct ArchiveView: View {
    enum Filter: Hashable { case all, tx, rx, starred }

    @EnvironmentObject private var sessions: SessionStore
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var benchmark: BenchmarkController
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var selectedID: UUID?
    @State private var confirm: ConfirmRequest?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filtered: [SessionSummary] {
        sessions.sessions.filter { summary in
            switch filter {
            case .all: break
            case .tx: if !summary.isTransmitter { return false }
            case .rx: if summary.isTransmitter { return false }
            case .starred: if !summary.starred { return false }
            }
            guard !search.isEmpty else { return true }
            let haystack = "\(summary.configuration.testID) \(summary.configuration.pattern.displayName) \(summary.outcome) \(summary.role)"
            return haystack.localizedCaseInsensitiveContains(search)
        }
    }

    private var selected: SessionSummary? {
        filtered.first { $0.id == selectedID } ?? filtered.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                TitlePlate(title: "ARCHIVE", systemImage: "folder")
                SegmentedSelector(options: [
                    .init(value: Filter.all, title: "ALL (\(sessions.sessions.count))", systemImage: "tray"),
                    .init(value: Filter.tx, title: "TX (\(sessions.sessions.filter(\.isTransmitter).count))", systemImage: "arrow.up"),
                    .init(value: Filter.rx, title: "RX (\(sessions.sessions.filter { !$0.isTransmitter }.count))", systemImage: "arrow.down"),
                    .init(value: Filter.starred, title: "★ \(sessions.sessions.filter(\.starred).count)", systemImage: nil)
                ], selection: $filter, height: 48, fontSize: 13, accessibilityLabel: "Archive filter")
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                        TextField("Search sessions…", text: $search).autocorrectionDisabled()
                    }
                    .foregroundStyle(OF.navyText)
                    .padding(.horizontal, 14).frame(minHeight: 46)
                    .background(MetalSurface(cornerRadius: 23, raised: false))
                    Menu {
                        Label("Benchmark sessions", systemImage: "checkmark")
                        Button("Text messages — Phase 2") {}.disabled(true)
                        Button("Images — Phase 2") {}.disabled(true)
                    } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 20))
                    }
                    .buttonStyle(MetalKeyButtonStyle())
                    .accessibilityLabel("Content filter")
                }
                if filtered.isEmpty {
                    emptyState
                } else {
                    list
                    if let summary = selected { detail(summary) }
                    actions
                }
            }
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .confirmOverlay($confirm)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(OF.displaySecondary)
            Text(sessions.sessions.isEmpty ? "No sessions yet" : "No matching sessions")
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(OF.displayText)
            Text("Run a TEST to create a real benchmark session. Nothing here is sample data.")
                .font(.system(size: 14)).foregroundStyle(OF.displaySecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .navyPanel()
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(filtered.prefix(50)) { summary in
                let isSelected = summary.id == selected?.id
                Button {
                    withAnimation(reduceMotion ? nil : Motion.selection) { selectedID = summary.id }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: summary.isTransmitter ? "arrow.up" : "arrow.down").font(.system(size: 16, weight: .medium))
                        Text(summary.role).font(OF.mono(14, weight: .medium)).frame(width: 28, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(summary.configuration.testID) · \(summary.configuration.pattern.displayName)")
                                .font(OF.mono(14)).lineLimit(1)
                            Text(summary.outcome).font(.system(size: 11)).lineLimit(1).opacity(0.8)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(summary.startedAt, format: .dateTime.month(.abbreviated).day().hour().minute()).font(OF.mono(11))
                            Text("\(summary.configuration.symbolRate) sym/s").font(OF.mono(11))
                        }
                        Button {
                            sessions.toggleStar(summary)
                        } label: {
                            Image(systemName: summary.starred ? "star.fill" : "star").font(.system(size: 18))
                                .foregroundStyle(summary.starred ? OF.cyan : (isSelected ? OF.displayText : OF.navyText))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(summary.starred ? "Unstar" : "Star")
                    }
                    .foregroundStyle(isSelected ? OF.displayText : OF.navyText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 56)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [OF.buttonTop, OF.buttonBottom], startPoint: .top, endPoint: .bottom))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(OF.cyan.opacity(0.7), lineWidth: 1))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                Divider().opacity(isSelected ? 0 : 1)
            }
        }
        .padding(6)
        .background(MetalSurface(cornerRadius: 18, raised: false))
    }

    private func detail(_ summary: SessionSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: summary.isTransmitter ? "arrow.up" : "arrow.down")
                Text("\(summary.role) BENCHMARK").font(.system(size: 17, weight: .semibold)).tracking(2)
                Spacer()
                Text(summary.startedAt, format: .dateTime.year().month(.abbreviated).day().hour().minute().second())
                    .font(OF.mono(12))
                Image(systemName: summary.starred ? "star.fill" : "star").foregroundStyle(summary.starred ? OF.cyan : OF.displaySecondary)
            }
            .foregroundStyle(OF.displayText)
            Divider().overlay(OF.displayText.opacity(0.2))
            Text(summary.outcome).font(.system(size: 15, weight: .medium)).foregroundStyle(OF.displayText)
            ForEach(summary.lines, id: \.label) { line in
                HStack {
                    Text(line.label).font(.system(size: 14))
                    Spacer()
                    Text(line.value).font(OF.mono(13))
                }
                .foregroundStyle(OF.displayText)
            }
            if !summary.distanceNote.isEmpty || !summary.ambientNote.isEmpty {
                Text("Notes: \(summary.distanceNote) \(summary.ambientNote)").font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
            }
            Divider().overlay(OF.displayText.opacity(0.2))
            HStack(spacing: 14) {
                Label(summary.configuration.pattern.usesLineCode ? summary.configuration.lineCode.rawValue : "Physical", systemImage: "waveform.path.ecg")
                Label("\(summary.configuration.symbolRate) sym/s", systemImage: "speedometer")
                Label("\(summary.configuration.durationSeconds) s", systemImage: "timer")
            }
            .font(.system(size: 13)).foregroundStyle(OF.displaySecondary)
            Text("Archive entries record what this phone did or observed. A TX entry does not imply delivery.")
                .font(.system(size: 11)).foregroundStyle(OF.displaySecondary)
        }
        .padding(16)
        .navyPanel(glow: true)
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                if let summary = selected { model.share(sessions.fileURLs(for: summary)) }
            } label: { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(MetalKeyButtonStyle())
                .accessibilityLabel("Share session files")
            Button {
                if let summary = selected {
                    UIPasteboard.general.string = summaryText(summary)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
            } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                .buttonStyle(MetalKeyButtonStyle())
                .accessibilityLabel(copied ? "Copied" : "Copy summary")
            Button {
                guard let summary = selected else { return }
                confirm = ConfirmRequest(title: "Delete this session?",
                                         message: "Its exported files are removed from this phone. This cannot be undone.",
                                         confirmTitle: "Delete") {
                    sessions.delete(summary)
                    selectedID = nil
                }
            } label: { Image(systemName: "trash") }
                .buttonStyle(MetalKeyButtonStyle())
                .accessibilityLabel("Delete session")
            Rectangle().fill(OF.silverShadow).frame(width: 1, height: 40).accessibilityHidden(true)
            Button {
                if let summary = selected { model.replay(summary) }
            } label: {
                Label("REPLAY", systemImage: "play").font(.system(size: 17, weight: .semibold)).tracking(3)
            }
            .buttonStyle(NavyActionButtonStyle(height: 52))
            .disabled(benchmark.isActive)
            .accessibilityHint("Loads this configuration into TEST without starting")
        }
    }

    private func summaryText(_ summary: SessionSummary) -> String {
        var lines = ["OptiFlash \(summary.role) benchmark \(summary.configuration.testID)",
                     "Started: \(summary.startedAt.formatted(.iso8601))",
                     "Outcome: \(summary.outcome)"]
        lines += summary.lines.map { "\($0.label): \($0.value)" }
        return lines.joined(separator: "\n")
    }
}
