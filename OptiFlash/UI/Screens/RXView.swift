import OptiFlashCore
import SwiftUI

/// RX TEXT (reference 03, authoritative). Live camera preview, ROI and the
/// measured signal trace are real; Morse decoding is gated until Phase 2.
struct RXView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 12) {
            SegmentedSelector(options: [
                .init(value: ContentKind.text, title: "TEXT", systemImage: "line.3.horizontal"),
                .init(value: ContentKind.image, title: "IMAGE", systemImage: "photo")
            ], selection: $model.rxContent, accessibilityLabel: "Receive content type")
            if model.rxContent == .text {
                VStack(spacing: 12) {
                    CameraPanel(title: "RX — RECEIVE (CAMERA)")
                    LiveSignalPanel()
                    decodedPanel
                    HStack(spacing: 12) {
                        LabeledMenuPicker(caption: "Decoding", options: [(0, "Morse (International)")], selection: .constant(0), enabled: false)
                        LabeledMenuPicker(caption: "Threshold", options: [(false, "Auto"), (true, "Manual")],
                                          selection: Binding(get: { settings.manualThreshold }, set: { value in
                                              settings.manualThreshold = value
                                              camera.updateMonitorThreshold(settings.thresholdMode)
                                          }))
                            .frame(maxWidth: 140)
                    }
                    HStack(spacing: 10) {
                        Button {} label: { Image(systemName: "bookmark") }.buttonStyle(MetalKeyButtonStyle()).disabled(true)
                            .accessibilityLabel("Save received text")
                        Button {} label: { Image(systemName: "doc.on.doc") }.buttonStyle(MetalKeyButtonStyle()).disabled(true)
                            .accessibilityLabel("Copy received text")
                        Button {} label: { Image(systemName: "trash") }.buttonStyle(MetalKeyButtonStyle()).disabled(true)
                            .accessibilityLabel("Clear received text")
                        Rectangle().fill(OF.silverShadow).frame(width: 1, height: 40).accessibilityHidden(true)
                        Button {} label: {
                            Label("START RECEIVING", systemImage: "play.fill").font(.system(size: 15, weight: .semibold)).tracking(2)
                        }
                        .buttonStyle(NavyActionButtonStyle(height: 50))
                        .disabled(true)
                        .accessibilityHint("Available after calibration")
                    }
                    GateNotice(text: "Text decoding unlocks in Phase 2. The preview and trace above are live camera measurements you can use to aim; run RX benchmarks from the TEST position.")
                }
                .transition(.opacity)
            } else {
                ImageGatePanel(transmit: false).transition(.opacity)
            }
        }
    }

    private var decodedPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No text decoded. Morse receive is not enabled in Phase 1.")
                .font(OF.mono(15)).foregroundStyle(OF.displaySecondary)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
            HStack { Spacer(); Text("0 chars received").font(OF.mono(13)).foregroundStyle(OF.displaySecondary) }
        }
        .padding(14)
        .navyPanel()
    }
}

/// Header + real measured luminance trace from the active camera pipeline.
struct LiveSignalPanel: View {
    @EnvironmentObject private var camera: CameraController

    var body: some View {
        let snapshot = camera.snapshot
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 16))
                Text("OPTICAL SIGNAL (LIVE)").font(.system(size: 14, weight: .medium)).tracking(1.6)
                Spacer()
                Text(statusText(snapshot)).font(OF.mono(12)).foregroundStyle(statusColor(snapshot))
            }
            .foregroundStyle(OF.displayText)
            SignalTrace(points: snapshot.trace, low: snapshot.traceLow, high: snapshot.traceHigh)
                .frame(height: 84)
            HStack {
                Text("ROI luma · camera frames").font(.system(size: 11)).foregroundStyle(OF.displaySecondary)
                Spacer()
                if let fps = snapshot.measuredFPS {
                    Text(String(format: "%.1f fps measured", fps)).font(OF.mono(11)).foregroundStyle(OF.displaySecondary)
                }
            }
        }
        .padding(12)
        .navyPanel()
    }

    private func statusText(_ snapshot: ReceiverSnapshot) -> String {
        if !camera.isRunning { return "camera off" }
        if snapshot.clipped { return "\(snapshot.status.rawValue.lowercased()) · clipped" }
        return snapshot.status.rawValue.lowercased()
    }

    private func statusColor(_ snapshot: ReceiverSnapshot) -> Color {
        switch snapshot.status {
        case .synchronized, .decoding: return OF.cyan
        case .signalLost: return OF.warning
        default: return OF.displaySecondary
        }
    }
}
