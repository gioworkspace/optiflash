import OptiFlashCore
import SwiftUI

/// TEST (reference 02, corrected): explicit TX/RX role, two rows of shared
/// controls, role-specific controls, exact duration fit, real progress and
/// the latest real result (or "Not measured").
struct TestView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var benchmark: BenchmarkController
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var settings: SettingsStore
    @State private var seedText = ""
    @State private var showSafety = false
    @State private var showNotes = false
    @State private var planCache: (TestConfiguration, [Bool])?

    private var configuration: Binding<TestConfiguration> { $benchmark.configuration }
    private var locked: Bool { benchmark.isActive }

    var body: some View {
        VStack(spacing: 12) {
            SegmentedSelector(options: [
                .init(value: TestRole.transmitter, title: "TX TEST", systemImage: "rays", enabled: !locked || benchmark.role == .transmitter),
                .init(value: TestRole.receiver, title: "RX TEST", systemImage: "camera.viewfinder", enabled: !locked || benchmark.role == .receiver)
            ], selection: Binding(get: { benchmark.role }, set: { model.setRole($0) }), height: 48, fontSize: 15,
               accessibilityLabel: "Test role")

            if benchmark.role == .receiver {
                CameraPanel(title: "RX TEST — CAMERA", height: 180).transition(.opacity)
            }
            displayPanel
            sharedControls
            roleControls
            fitPanel
            notesPanel
            ActionBay {
                Button {
                    if locked {
                        benchmark.stop(.userStop)
                    } else if benchmark.role == .transmitter {
                        showSafety = true
                    } else {
                        benchmark.startReceive()
                    }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: locked ? "stop.fill" : "play").font(.system(size: 22))
                        Rectangle().fill(OF.displayText.opacity(0.3)).frame(width: 1, height: 26)
                        Text(locked ? "STOP TEST" : "RUN TEST")
                    }
                }
                .buttonStyle(NavyActionButtonStyle())
                .disabled(!locked && !startBlockers.isEmpty)
                .accessibilityHint(locked ? "Stops immediately" : (startBlockers.first ?? (benchmark.role == .transmitter ? "Opens the safety confirmation" : "Starts listening")))
            }
            if !locked && !startBlockers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(startBlockers, id: \.self) { blocker in
                        Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(OF.warning)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ResultsPanel()
        }
        .onAppear { seedText = String(benchmark.configuration.seed) }
        .onChange(of: benchmark.configuration.seed) { _, seed in
            if UInt32(seedText) != seed { seedText = String(seed) }
        }
        .sheet(isPresented: $showSafety) {
            SafetySheet(onArm: {
                showSafety = false
                benchmark.startTransmit()
            })
        }
    }

    private var startBlockers: [String] {
        if benchmark.role == .transmitter {
            return benchmark.transmitBlockers(confirmed: true)
        }
        return benchmark.receiveBlockers()
    }

    // MARK: Display

    private var displayPanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text("BENCHMARK / CALIBRATION TEST").font(.system(size: 14, weight: .medium)).tracking(1.5)
                    .foregroundStyle(OF.displayText).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                StateChip(text: phaseLabel, lit: benchmark.phase == .running, color: benchmark.phase == .running ? OF.cyan : OF.inactive)
            }
            if benchmark.role == .transmitter {
                VStack(alignment: .leading, spacing: 2) {
                    CommandTrace(symbols: plannedSymbols, currentIndex: benchmark.activeRole == .transmitter ? benchmark.txProgress.symbolIndex : 0)
                        .frame(height: 70)
                    Text(benchmark.activeRole == .transmitter ? "COMMANDED schedule (torch API calls, not measured light)" : "Planned schedule preview (commanded, not measured)")
                        .font(.system(size: 11)).foregroundStyle(OF.displaySecondary)
                }
            } else {
                SignalTrace(points: camera.snapshot.trace, low: camera.snapshot.traceLow, high: camera.snapshot.traceHigh)
                    .frame(height: 80)
            }
            Divider().overlay(OF.displayText.opacity(0.2))
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: statusIcon).font(.system(size: 28)).foregroundStyle(benchmark.phase == .running ? OF.cyan : OF.displaySecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.system(size: 17, weight: .semibold)).foregroundStyle(OF.displayText)
                    Text(benchmark.describe(benchmark.configuration)).font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(progressText).font(OF.mono(15, weight: .medium)).foregroundStyle(OF.displayText)
                    ProgressView(value: progressFraction).tint(OF.cyan).frame(width: 120)
                        .accessibilityLabel("Progress from actual engine events")
                }
            }
        }
        .padding(14)
        .navyPanel(glow: benchmark.phase == .running)
    }

    private var phaseLabel: String {
        switch benchmark.phase {
        case .idle: return "IDLE"
        case .running: return benchmark.activeRole == .transmitter ? "TX LIVE" : "RX LIVE"
        default: return benchmark.phase.rawValue.uppercased()
        }
    }

    private var statusIcon: String {
        switch benchmark.phase {
        case .running: return benchmark.role == .transmitter ? "rays" : "waveform.path.ecg"
        case .stopping: return "stop.circle"
        default: return "circle.dashed"
        }
    }

    private var statusTitle: String {
        if benchmark.phase == .running {
            if benchmark.activeRole == .transmitter { return "Transmitting test pattern" }
            return "Receiver: \(camera.snapshot.status.rawValue)"
        }
        if benchmark.phase == .stopping { return "Stopping…" }
        return benchmark.latest == nil ? "Not measured" : "Ready"
    }

    private var progressText: String {
        let planned = Double(benchmark.configuration.durationSeconds)
        if benchmark.activeRole == .transmitter {
            let progress = benchmark.txProgress
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = progress.originNanoseconds > 0 && now > progress.originNanoseconds ? Double(now - progress.originNanoseconds) / 1e9 : 0
            return "\(clock(elapsed)) / \(clock(planned))"
        }
        if benchmark.activeRole == .receiver {
            return "listen \(clock(camera.snapshot.listeningSeconds))"
        }
        return "— / \(clock(planned))"
    }

    private var progressFraction: Double {
        if benchmark.activeRole == .transmitter {
            let p = benchmark.txProgress
            return p.totalSymbols > 0 ? min(1, Double(p.symbolIndex) / Double(p.totalSymbols)) : 0
        }
        if benchmark.activeRole == .receiver {
            let s = camera.snapshot
            if benchmark.configuration.pattern == .framed {
                let seen = s.packetsValid + s.packetsCRCFailed + s.packetsErasure + s.packetsIncomplete
                return s.plannedPackets > 0 ? min(1, Double(seen) / Double(s.plannedPackets)) : 0
            }
            return s.rawSymbolsPlanned > 0 ? min(1, Double(s.rawSymbolsObserved) / Double(s.rawSymbolsPlanned)) : 0
        }
        return 0
    }

    private func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02ld:%02ld", s / 60, s % 60)
    }

    private var plannedSymbols: [Bool] {
        if let cache = planCache, cache.0 == benchmark.configuration { return cache.1 }
        let symbols = (try? ReferencePlan(configuration: benchmark.configuration))?.symbols ?? []
        DispatchQueue.main.async { planCache = (benchmark.configuration, symbols) }
        return symbols
    }

    // MARK: Controls

    private var sharedControls: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                MetalTextField(caption: "Test ID", text: Binding(get: { benchmark.configuration.testID }, set: { value in
                    let filtered = value.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
                    benchmark.configuration.testID = String(filtered.prefix(16))
                }), enabled: !locked)
                VStack(spacing: 6) {
                    FieldCaption(text: "Seed")
                    HStack(spacing: 6) {
                        TextField("Seed", text: $seedText)
                            .font(OF.mono(16)).foregroundStyle(locked ? OF.inactive : OF.navyText)
                            .keyboardType(.numberPad)
                            .onChange(of: seedText) { _, text in
                                if let value = UInt32(text), value != 0 { benchmark.configuration.seed = value }
                            }
                            .accessibilityLabel("Seed")
                        Button {
                            benchmark.configuration.seed = UInt32.random(in: 1...UInt32.max)
                        } label: { Image(systemName: "dice").font(.system(size: 16)) }
                        .foregroundStyle(OF.navyText)
                        .frame(minWidth: 32, minHeight: 44)
                        .accessibilityLabel("New random seed")
                    }
                    .padding(.leading, 12).padding(.trailing, 4)
                    .frame(minHeight: 44)
                    .background(MetalSurface(cornerRadius: 14, raised: false))
                    .disabled(locked)
                }
                LabeledMenuPicker(caption: "Rate (sym/s)", options: TestConfiguration.supportedRates.map { ($0, "\($0)") },
                                  selection: configuration.symbolRate, enabled: !locked)
                    .frame(maxWidth: 110)
            }
            HStack(alignment: .bottom, spacing: 10) {
                LabeledMenuPicker(caption: "Pattern", options: TestPattern.allCases.map { ($0, $0.displayName) },
                                  selection: configuration.pattern, enabled: !locked)
                if benchmark.configuration.pattern.usesLineCode {
                    LabeledMenuPicker(caption: "Line code", options: LineCode.allCases.map { ($0, $0.rawValue) },
                                      selection: configuration.lineCode, enabled: !locked)
                } else {
                    VStack(spacing: 6) {
                        FieldCaption(text: "Line code")
                        MetalMenuLabel(text: "N/A (physical)", enabled: false)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Line code not applicable to physical patterns")
                }
                LabeledMenuPicker(caption: "Duration", options: TestConfiguration.supportedDurations.map { ($0, "\($0) s") },
                                  selection: configuration.durationSeconds, enabled: !locked)
                    .frame(maxWidth: 100)
            }
        }
    }

    private var roleControls: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if benchmark.configuration.pattern == .framed {
                LabeledMenuPicker(caption: "Payload", options: TestConfiguration.supportedPayloadLengths.map { ($0, "\($0) B") },
                                  selection: configuration.payloadLength, enabled: !locked)
            }
            if benchmark.role == .transmitter {
                LabeledMenuPicker(caption: "Brightness (requested)", options: SettingsStore.torchLevels.map { ($0, String(format: "%.0f%%", $0 * 100)) },
                                  selection: configuration.torchLevel, enabled: !locked)
            } else {
                LabeledMenuPicker(caption: "Camera", options: camera.formatOptions.map { ($0.fps, $0.label) },
                                  selection: Binding(get: { camera.activeOption?.fps ?? 0 }, set: { fps in
                                      if let option = camera.formatOptions.first(where: { $0.fps == fps }) {
                                          camera.select(option: option)
                                          settings.preferredFPS = fps
                                      }
                                  }), enabled: !locked && !camera.formatOptions.isEmpty)
                LabeledMenuPicker(caption: "Threshold", options: [(false, "Auto"), (true, "Manual")],
                                  selection: Binding(get: { settings.manualThreshold }, set: { settings.manualThreshold = $0 }),
                                  enabled: !locked)
                    .frame(maxWidth: 120)
            }
        }
    }

    private var fitPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(fitText).font(OF.mono(12)).foregroundStyle(OF.navyText)
            if benchmark.role == .receiver, let fps = camera.activeOption?.fps {
                let ratio = fps / Double(benchmark.configuration.symbolRate)
                Text(String(format: "%.1f camera frames per symbol (configured).%@", ratio, ratio < 2 ? " Below 2: expect erasures." : ""))
                    .font(OF.mono(12)).foregroundStyle(ratio < 2 ? OF.warning : OF.navyText.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MetalSurface(cornerRadius: 14, raised: false))
        .accessibilityElement(children: .combine)
    }

    private var fitText: String {
        let c = benchmark.configuration
        if let fit = c.framedFit() {
            if !fit.fits { return "No complete packet fits in \(c.durationSeconds) s at \(c.symbolRate) symbols/s." }
            return String(format: "Fits %ld packets (%ld B) · %ld/%ld symbols · zero-error theoretical %.2f bits/s",
                          fit.packetCount, fit.payloadBytes, fit.scheduledSymbols, fit.symbolBudget, fit.nominalGoodputBitsPerSecond)
        }
        if let fit = c.rawFit() {
            if !fit.fits { return "Too short: calibration + sync + guard need 72 symbols plus data." }
            return String(format: "%ld data symbols · %ld/%ld symbols scheduled · raw pattern: no packet metrics",
                          fit.dataSymbols, fit.scheduledSymbols, fit.symbolBudget)
        }
        return "Invalid configuration"
    }

    private var notesPanel: some View {
        DisclosureGroup(isExpanded: $showNotes) {
            VStack(spacing: 10) {
                MetalTextField(caption: "Distance (manual)", text: $benchmark.distanceNote, keyboard: .default, enabled: !locked)
                MetalTextField(caption: "Ambient / setup (manual)", text: $benchmark.ambientNote, keyboard: .default, enabled: !locked)
            }
            .padding(.top, 8)
        } label: {
            Text("SESSION NOTES (exported)").font(.system(size: 13, weight: .medium)).tracking(1.3).foregroundStyle(OF.navyText)
        }
        .tint(OF.navyText)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(MetalSurface(cornerRadius: 14, raised: false))
    }
}

/// Latest real result for this device, or "Not measured".
struct ResultsPanel: View {
    @EnvironmentObject private var benchmark: BenchmarkController
    @EnvironmentObject private var sessions: SessionStore
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RESULTS").font(.system(size: 15, weight: .semibold)).tracking(1.5)
                Text(benchmark.latest.map { "(LATEST \($0.role.rawValue) RUN)" } ?? "(LATEST RUN)").font(.system(size: 13)).tracking(1)
                Spacer()
                if let latest = benchmark.latest {
                    Text(badge(latest.outcome)).font(.system(size: 11, weight: .semibold)).tracking(1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(badgeColor(latest.outcome).opacity(0.18)))
                        .overlay(Capsule().stroke(badgeColor(latest.outcome), lineWidth: 1))
                        .foregroundStyle(badgeColor(latest.outcome))
                }
            }
            .foregroundStyle(OF.navyText)
            if let latest = benchmark.latest {
                Text("\(latest.configuration.testID) · \(benchmark.describe(latest.configuration))").font(.system(size: 12))
                    .foregroundStyle(OF.navyText.opacity(0.75))
                ForEach(latest.lines) { line in
                    HStack {
                        Text(line.label).font(.system(size: 15))
                        Spacer()
                        Text(line.value).font(OF.mono(14, weight: .medium)).multilineTextAlignment(.trailing)
                    }
                    .foregroundStyle(OF.navyText)
                    Divider()
                }
                if latest.role == .transmitter {
                    Text("Transmitter cannot know delivery. Compare with the receiver's export.").font(.system(size: 12))
                        .foregroundStyle(OF.navyText.opacity(0.75))
                }
                HStack {
                    Spacer()
                    Button {
                        if let summary = latest.summary { model.share(sessions.fileURLs(for: summary)) }
                    } label: {
                        Label("EXPORT FILES", systemImage: "square.and.arrow.up").font(.system(size: 14, weight: .semibold)).tracking(1.2)
                            .padding(.horizontal, 12)
                    }
                    .buttonStyle(MetalKeyButtonStyle())
                    .disabled(latest.summary == nil)
                }
            } else {
                Text("Not measured").font(.system(size: 17, weight: .medium)).foregroundStyle(OF.navyText.opacity(0.7))
                Text("Results appear only after a real optical trial on this device.").font(.system(size: 13))
                    .foregroundStyle(OF.navyText.opacity(0.65))
            }
        }
        .padding(16)
        .background(MetalSurface(cornerRadius: 18))
        .accessibilityElement(children: .contain)
    }

    private func badge(_ outcome: String) -> String {
        if outcome.hasPrefix("completed") || outcome.hasPrefix("emission complete") || outcome.hasPrefix("Emission complete") { return "COMPLETED" }
        if outcome.hasPrefix("failed") { return "FAILED" }
        return "ENDED EARLY"
    }

    private func badgeColor(_ outcome: String) -> Color {
        switch badge(outcome) {
        case "COMPLETED": return OF.success
        case "FAILED": return OF.error
        default: return OF.warning
        }
    }
}

/// Explicit shielded low-brightness confirmation, required for every TX session.
struct SafetySheet: View {
    var onArm: () -> Void
    /// Light messages pass their own summary and blockers.
    var summary: String? = nil
    var blockersOverride: [String]? = nil
    @EnvironmentObject private var benchmark: BenchmarkController
    @Environment(\.dismiss) private var dismiss
    @State private var shielded = false
    @State private var ventilated = false
    @State private var noViewing = false
    @State private var lowBrightness = false

    private var allChecked: Bool { shielded && ventilated && noViewing && lowBrightness }

    var body: some View {
        ZStack {
            IvoryBackground()
            ScrollView {
                VStack(spacing: 14) {
                    TitlePlate(title: "SAFETY", systemImage: "exclamationmark.triangle")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Visible flashing light can trigger seizures in people with photosensitive epilepsy.")
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(OF.displayText)
                        Text("Shield both phones from people and animals, keep the setup ventilated, never look into the flash and stop immediately on any discomfort. The torch stops on Stop, app background, serious thermal state, interruption or timeout. Nothing restarts automatically.")
                            .font(.system(size: 14)).foregroundStyle(OF.displaySecondary).fixedSize(horizontal: false, vertical: true)
                        Divider().overlay(OF.displayText.opacity(0.2))
                        Toggle("Optical path is physically shielded from people and animals", isOn: $shielded)
                        Toggle("Setup is ventilated; phones are not covered", isOn: $ventilated)
                        Toggle("Nobody will look directly at the flash", isOn: $noViewing)
                        Toggle(String(format: "Lowest practical brightness is set (requested %.0f%%)", benchmark.configuration.torchLevel * 100), isOn: $lowBrightness)
                    }
                    .toggleStyle(.switch)
                    .tint(OF.cyan)
                    .font(.system(size: 15))
                    .foregroundStyle(OF.displayText)
                    .padding(16)
                    .navyPanel()
                    Text(summary ?? "\(benchmark.configuration.testID) · \(benchmark.describe(benchmark.configuration))")
                        .font(OF.mono(13)).foregroundStyle(OF.navyText).multilineTextAlignment(.center)
                    let blockers = blockersOverride ?? benchmark.transmitBlockers(confirmed: true)
                    ForEach(blockers, id: \.self) { blocker in
                        Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(OF.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ActionBay {
                        Button("ARM & TRANSMIT") { onArm() }
                            .buttonStyle(NavyActionButtonStyle())
                            .disabled(!allChecked || !blockers.isEmpty)
                    }
                    Button("Cancel") { dismiss() }
                        .buttonStyle(MetalKeyButtonStyle())
                        .font(.system(size: 16, weight: .medium))
                }
                .padding(16)
            }
        }
        .interactiveDismissDisabled(false)
    }
}
