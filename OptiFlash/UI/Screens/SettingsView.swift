import AVFoundation
import OptiFlashCore
import SwiftUI

/// SETTINGS (reference 06, corrected): only settings for implemented
/// controls. No Burst/Continuous, no protection toggles, no fake quota.
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var sessions: SessionStore
    @EnvironmentObject private var events: EventLog
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var model: AppModel
    @State private var confirm: ConfirmRequest?
    @State private var storageBytes: Int64 = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                TitlePlate(title: "SETTINGS", systemImage: "gearshape")
                section("General", icon: "slider.horizontal.3") {
                    row("Default content", icon: "textformat.size") {
                        Text("Text").font(.system(size: 15)).foregroundStyle(OF.displayText)
                    }
                    row("Haptic feedback", icon: "hand.tap") {
                        Toggle("", isOn: $settings.hapticsEnabled).labelsHidden().tint(OF.cyan)
                            .accessibilityLabel("Haptic feedback for deliberate actions")
                    }
                    row("Morse rate", icon: "speedometer") {
                        Text("Available after calibration").font(.system(size: 13)).foregroundStyle(OF.inactive)
                    }
                    Text("International Morse (ITU-R M.1677-1) cannot preserve lowercase, accents or emoji; text mode arrives in Phase 2 with a visible normalized preview.")
                        .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                }
                section("Receive (RX)", icon: "antenna.radiowaves.left.and.right") {
                    row("Detection threshold", icon: "scope") {
                        Picker("Detection threshold", selection: $settings.manualThreshold) {
                            Text("Auto").tag(false)
                            Text("Manual").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .onChange(of: settings.manualThreshold) { _, _ in camera.updateMonitorThreshold(settings.thresholdMode) }
                    }
                    if settings.manualThreshold {
                        row(String(format: "Level %.2f (normalized luma)", settings.manualThresholdLevel), icon: "dial.low") {
                            Slider(value: $settings.manualThresholdLevel, in: 0.05...0.95, step: 0.01).tint(OF.cyan).frame(width: 150)
                                .onChange(of: settings.manualThresholdLevel) { _, _ in camera.updateMonitorThreshold(settings.thresholdMode) }
                                .accessibilityLabel("Manual threshold level")
                        }
                    }
                    row("Preferred frame rate", icon: "camera") {
                        Menu {
                            Button("Highest supported") { settings.preferredFPS = 0 }
                            ForEach([30.0, 60.0, 120.0, 240.0], id: \.self) { fps in
                                Button("\(Int(fps)) fps") { settings.preferredFPS = fps }
                            }
                        } label: {
                            Text(settings.preferredFPS > 0 ? "\(Int(settings.preferredFPS)) fps" : "Highest supported")
                                .font(.system(size: 15)).foregroundStyle(OF.displayText)
                        }
                    }
                    row("Exposure", icon: "sun.max") {
                        Picker("Exposure", selection: Binding(get: { settings.exposureChoice }, set: { choice in
                            settings.exposureChoice = choice
                            camera.setExposureChoice(choice)
                        })) {
                            ForEach(ExposureChoice.allCases) { Text($0 == .auto ? "Auto" : "Short").tag($0) }
                        }
                        .pickerStyle(.segmented).frame(width: 170)
                    }
                    Text("Only formats the camera reports are offered (actual rates are measured, not assumed). Noise filtering is not implemented in Phase 1.")
                        .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                }
                section("Transmit (TX)", icon: "rays") {
                    row(String(format: "Default torch level %.0f%% (requested)", settings.defaultTorchLevel * 100), icon: "sun.min") {
                        Menu {
                            ForEach(SettingsStore.torchLevels, id: \.self) { level in
                                Button(String(format: "%.0f%%", level * 100)) { settings.defaultTorchLevel = level }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down").foregroundStyle(OF.displayText).frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Default torch level")
                    }
                    row("Safety confirmation", icon: "exclamationmark.shield") {
                        Label("Always required", systemImage: "lock.fill").font(.system(size: 14)).foregroundStyle(OF.displayText)
                    }
                    Text("Use the lowest level the receiver can detect. The level is an API request, not a light measurement. Fixed ON level per test; no brightness encoding.")
                        .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                }
                section("Storage & data", icon: "cylinder") {
                    row("Local storage used", icon: "folder") {
                        Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)).font(OF.mono(14)).foregroundStyle(OF.displayText)
                    }
                    actionRow("Export logs", icon: "doc.text") { model.share(events.exportFiles()) }
                    actionRow("Clear logs", icon: "trash") {
                        confirm = ConfirmRequest(title: "Clear all logs?", message: "Diagnostic events are removed. Archived sessions are kept.",
                                                 confirmTitle: "Clear logs") { events.clear(); refreshStorage() }
                    }
                    actionRow("Delete all sessions", icon: "trash.slash") {
                        confirm = ConfirmRequest(title: "Delete all sessions?", message: "Every archived benchmark session and its export files are removed from this phone.",
                                                 confirmTitle: "Delete all") { sessions.deleteAll(); refreshStorage() }
                    }
                }
                section("About", icon: "info.circle") {
                    row("OptiFlash", icon: "info.circle") {
                        Text("v\(DeviceInfo.appVersion) (\(DeviceInfo.appBuild)) · Phase 1").font(OF.mono(13)).foregroundStyle(OF.displayText)
                    }
                    row("Device", icon: "iphone") {
                        Text(DeviceInfo.modelIdentifier).font(OF.mono(13)).foregroundStyle(OF.displayText)
                    }
                    row("Camera permission", icon: "camera") {
                        Text(permissionText).font(.system(size: 14)).foregroundStyle(OF.displayText)
                    }
                    row("Rear torch", icon: "flashlight.on.fill") {
                        Text(torchText).font(.system(size: 14)).foregroundStyle(OF.displayText)
                    }
                    row("Calibration profile", icon: "chart.xyaxis.line") {
                        Text("None (Phase 2 gate)").font(.system(size: 14)).foregroundStyle(OF.inactive)
                    }
                    Text("Offline at runtime: no network, accounts, analytics or cloud. Local unit ID \(settings.unitID) is random, not a hardware serial. App icon is provisional.")
                        .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                }
            }
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .confirmOverlay($confirm)
        .onAppear { refreshStorage() }
    }

    private func refreshStorage() { storageBytes = sessions.storageBytes }

    private var permissionText: String {
        switch camera.authorization {
        case .authorized: return "Allowed"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private var torchText: String {
        if DeviceInfo.isSimulator { return "Unavailable (Simulator)" }
        guard let device = AVTorchDriver.rearTorchDevice() else { return "Not present" }
        return device.isTorchAvailable ? "Available" : "Currently unavailable"
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DisplaySectionHeader(title: title, systemImage: icon)
            content()
        }
        .padding(14)
        .navyPanel()
    }

    private func row<Trailing: View>(_ title: String, icon: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 26)
            Text(title).font(.system(size: 15)).lineLimit(2).minimumScaleFactor(0.8)
            Spacer(minLength: 6)
            trailing()
        }
        .foregroundStyle(OF.displayText)
        .frame(minHeight: 44)
    }

    private func actionRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 17)).frame(width: 26)
                Text(title).font(.system(size: 15))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(OF.displayText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
