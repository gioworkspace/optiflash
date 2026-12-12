import OptiFlashCore
import SwiftUI

/// RX (reference 03, authoritative). Live camera preview, ROI and measured
/// trace; received text or tiny images appear only once CRC-verified.
struct RXView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 12) {
            CameraPanel(title: "RX — RECEIVE (CAMERA)")
            LiveSignalPanel()
            MessageReceivePanel()
        }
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
