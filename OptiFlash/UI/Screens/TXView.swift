import SwiftUI

/// TX TEXT (reference 01). The editor and draft are real; Morse emission is
/// gated until the physical benchmark review (Phase 2), so TRANSMIT is
/// disabled with an explanation instead of being an inert enabled button.
struct TXView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var events: EventLog
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            SegmentedSelector(options: [
                .init(value: ContentKind.text, title: "TEXT", systemImage: "line.3.horizontal"),
                .init(value: ContentKind.image, title: "IMAGE", systemImage: "photo")
            ], selection: $model.txContent, accessibilityLabel: "Transmit content type")
            if model.txContent == .text {
                textContent.transition(.opacity)
            } else {
                ImageGatePanel(transmit: true).transition(.opacity)
            }
        }
    }

    private var textContent: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.textDraft)
                    .focused($editorFocused)
                    .font(OF.mono(16))
                    .foregroundStyle(OF.displayText)
                    .tint(OF.cyan)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 150, maxHeight: 220)
                    .padding(.trailing, 44)
                    .accessibilityLabel("Message draft")
                if model.textDraft.isEmpty {
                    Text("Write a message draft. It stays on this device.")
                        .font(OF.mono(15)).foregroundStyle(OF.displaySecondary)
                        .padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                Menu {
                    Button("Paste", systemImage: "doc.on.clipboard") {
                        if let text = UIPasteboard.general.string { model.textDraft += text }
                    }
                    Button("Copy draft", systemImage: "doc.on.doc") { UIPasteboard.general.string = model.textDraft }
                        .disabled(model.textDraft.isEmpty)
                    Button("Clear draft", systemImage: "trash", role: .destructive) { model.textDraft = "" }
                        .disabled(model.textDraft.isEmpty)
                } label: {
                    Image(systemName: "doc.text").font(.system(size: 18))
                }
                .buttonStyle(DisplayKeyButtonStyle())
                .accessibilityLabel("Draft actions")
            }
            .overlay(alignment: .bottomTrailing) {
                Text("\(model.textDraft.count) chars").font(OF.mono(13)).foregroundStyle(OF.displaySecondary)
                    .accessibilityLabel("\(model.textDraft.count) characters in draft")
            }
            .padding(14)
            .navyPanel()

            HStack(spacing: 12) {
                VStack(spacing: 6) {
                    FieldCaption(text: "Encoding")
                    HStack {
                        Text("International Morse").font(.system(size: 16)).foregroundStyle(OF.inactive)
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(minHeight: 44).background(MetalSurface(cornerRadius: 14))
                }
                LabeledMenuPicker(caption: "Rate", options: [(20, "20 WPM")], selection: .constant(20), enabled: false)
                    .frame(maxWidth: 150)
            }
            GateNotice(text: "Morse emission is gated until the physical benchmark has been reviewed (Phase 2). Use the TEST position to run optical benchmarks.")
            ActionBay {
                Button {
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "rays").font(.system(size: 22))
                        Rectangle().fill(OF.displayText.opacity(0.3)).frame(width: 1, height: 26)
                        Text("TRANSMIT")
                    }
                }
                .buttonStyle(NavyActionButtonStyle())
                .disabled(true)
                .accessibilityHint("Available after calibration")
            }
            RecentEventsPanel(categories: [.tx, .test])
        }
    }
}

/// Compact list of the latest real events (never sample content).
struct RecentEventsPanel: View {
    var categories: Set<LogEvent.Category>
    @EnvironmentObject private var events: EventLog

    var body: some View {
        let recent = Array(events.events.filter { categories.contains($0.category) }.prefix(3))
        if !recent.isEmpty {
            VStack(spacing: 0) {
                ForEach(recent) { event in
                    HStack(spacing: 12) {
                        Circle().fill(color(event.severity)).frame(width: 10, height: 10)
                        Text(event.date, format: .dateTime.hour().minute().second()).font(OF.mono(13))
                        Text(event.category.rawValue).font(OF.mono(13)).frame(width: 40, alignment: .leading)
                        Text(event.message).font(.system(size: 14)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(OF.navyText)
                    .padding(.vertical, 8)
                    if event.id != recent.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(MetalSurface(cornerRadius: 16, raised: false))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recent events")
        }
    }

    private func color(_ severity: LogEvent.Severity) -> Color {
        switch severity {
        case .info: return OF.inactive
        case .success: return OF.success
        case .warning: return OF.warning
        case .error: return OF.error
        }
    }
}
