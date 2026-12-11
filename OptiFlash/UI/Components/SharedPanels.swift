import AVFoundation
import OptiFlashCore
import SwiftUI
import UIKit

/// Native iOS share sheet (system UI) for exported files.
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// In-app confirmation dialog built from the metal/navy component system.
struct ConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    let action: () -> Void
}

struct ConfirmPanel: View {
    let title: String
    let message: String
    let confirmTitle: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture(perform: onCancel)
                .accessibilityHidden(true)
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(OF.warning)
                Text(title).font(.system(size: 20, weight: .semibold)).foregroundStyle(OF.navyText)
                    .multilineTextAlignment(.center)
                Text(message).font(.system(size: 15)).foregroundStyle(OF.navyText.opacity(0.85))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button(confirmTitle.uppercased(), action: onConfirm)
                    .buttonStyle(NavyActionButtonStyle(height: 50))
                Button("Cancel", action: onCancel)
                    .buttonStyle(MetalKeyButtonStyle())
                    .font(.system(size: 16, weight: .medium))
            }
            .padding(22)
            .background(MetalSurface(cornerRadius: 24))
            .screwCorners(inset: 10)
            .padding(.horizontal, 28)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
}

extension View {
    func confirmOverlay(_ request: Binding<ConfirmRequest?>) -> some View {
        overlay {
            if let value = request.wrappedValue {
                ConfirmPanel(title: value.title, message: value.message, confirmTitle: value.confirmTitle,
                             onConfirm: { request.wrappedValue = nil; value.action() },
                             onCancel: { request.wrappedValue = nil })
            }
        }
        .animation(.easeOut(duration: 0.18), value: request.wrappedValue?.id)
    }
}

/// Real camera preview with a draggable ROI, LOCK, exposure and zoom keys.
struct CameraPanel: View {
    var title: String
    var height: CGFloat = 210
    @EnvironmentObject private var camera: CameraController
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "camera").font(.system(size: 18))
                Text(title).font(.system(size: 15, weight: .medium)).tracking(2).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                StateChip(text: camera.isRecording ? "REC DATA" : (camera.isRunning ? "LIVE" : "OFF"), lit: camera.isRunning)
            }
            .foregroundStyle(OF.displayText)
            ZStack {
                previewContent
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Button {
                            camera.roiLocked.toggle()
                            Haptics.selection(enabled: settings.hapticsEnabled)
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: camera.roiLocked ? "lock.fill" : "scope").font(.system(size: 18))
                                Text(camera.roiLocked ? "LOCKED" : "LOCK")
                            }
                        }
                        .buttonStyle(DisplayKeyButtonStyle(active: camera.roiLocked))
                        .accessibilityLabel(camera.roiLocked ? "Unlock region of interest" : "Lock region of interest")
                        if camera.exposureCustomSupported {
                            Menu {
                                ForEach(ExposureChoice.allCases) { choice in
                                    Button {
                                        camera.setExposureChoice(choice)
                                        settings.exposureChoice = choice
                                    } label: {
                                        if camera.exposureChoice == choice { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                                    }
                                }
                            } label: {
                                VStack(spacing: 2) {
                                    Image(systemName: "sun.max").font(.system(size: 18))
                                    Text(camera.exposureChoice == .short ? "SHORT" : "EXP")
                                }
                            }
                            .buttonStyle(DisplayKeyButtonStyle(active: camera.exposureChoice == .short))
                            .disabled(camera.isRecording)
                            .accessibilityLabel("Exposure: \(camera.exposureChoice.title)")
                        }
                        Menu {
                            ForEach([1.0, 1.5, 2.0, 3.0].filter { $0 <= camera.maxZoom }, id: \.self) { zoom in
                                Button(String(format: "%.1f×", zoom)) { camera.setZoom(zoom) }
                            }
                        } label: {
                            Text(String(format: "%.1f×", camera.zoomFactor))
                        }
                        .buttonStyle(DisplayKeyButtonStyle())
                        .disabled(camera.isRecording || camera.maxZoom <= 1)
                        .accessibilityLabel(String(format: "Zoom %.1f", camera.zoomFactor))
                    }
                    .padding(8)
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.black.opacity(0.5), lineWidth: 1))
            if let error = camera.lastError {
                Text(error).font(.system(size: 12)).foregroundStyle(OF.warning).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .navyPanel()
    }

    @ViewBuilder private var previewContent: some View {
        if DeviceInfo.isSimulator {
            unavailable("Camera hardware is unavailable in Simulator. Hardware controls are disabled.")
        } else {
            switch camera.authorization {
            case .authorized:
                GeometryReader { geo in
                    ZStack {
                        CameraPreviewView(camera: camera)
                        ROIMarker(locked: camera.roiLocked)
                            .position(camera.roiCenter ?? CGPoint(x: geo.size.width / 2, y: geo.size.height / 2))
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        camera.setROI(layerPoint: value.location, layerSize: geo.size)
                    })
                    .onAppear {
                        if camera.roiCenter == nil {
                            camera.setROI(layerPoint: CGPoint(x: geo.size.width / 2, y: geo.size.height / 2), layerSize: geo.size)
                        }
                    }
                    .onChange(of: camera.activeOption) { _, _ in
                        if let center = camera.roiCenter, !camera.roiLocked {
                            camera.setROI(layerPoint: center, layerSize: geo.size)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Live rear camera preview. Drag to place the region of interest on the transmitter's flash.")
                }
            case .notDetermined:
                VStack(spacing: 12) {
                    Text("OptiFlash needs the rear camera to measure the other phone's light. No video is recorded.")
                        .font(.system(size: 14)).foregroundStyle(OF.displayText).multilineTextAlignment(.center)
                    Button("ALLOW CAMERA") { camera.requestAccess() }
                        .buttonStyle(NavyActionButtonStyle(height: 44))
                        .frame(maxWidth: 220)
                }
                .padding()
                .padding(.trailing, 56) // keep clear of the LOCK / zoom key column
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.35))
            default:
                VStack(spacing: 12) {
                    Text("Camera access is off. Enable it in iOS Settings to receive or run RX tests.")
                        .font(.system(size: 14)).foregroundStyle(OF.displayText).multilineTextAlignment(.center)
                    Button("OPEN SETTINGS") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(NavyActionButtonStyle(height: 44))
                    .frame(maxWidth: 220)
                }
                .padding()
                .padding(.trailing, 56) // keep clear of the LOCK / zoom key column
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.35))
            }
        }
    }

    private func unavailable(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(OF.displaySecondary).multilineTextAlignment(.center)
            .padding().padding(.trailing, 56).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.35))
    }
}

/// Cyan corner brackets + crosshair marking the sampled ROI.
struct ROIMarker: View {
    var locked: Bool
    var body: some View {
        let side = CameraController.roiSidePoints
        Canvas { context, size in
            let l: CGFloat = 14
            var path = Path()
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0, 0, 1, 1), (size.width, 0, -1, 1),
                                                                    (0, size.height, 1, -1), (size.width, size.height, -1, -1)]
            for (x, y, dx, dy) in corners {
                path.move(to: CGPoint(x: x, y: y + dy * l)); path.addLine(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x + dx * l, y: y))
            }
            path.move(to: CGPoint(x: size.width / 2 - 7, y: size.height / 2)); path.addLine(to: CGPoint(x: size.width / 2 + 7, y: size.height / 2))
            path.move(to: CGPoint(x: size.width / 2, y: size.height / 2 - 7)); path.addLine(to: CGPoint(x: size.width / 2, y: size.height / 2 + 7))
            context.addFilter(.shadow(color: OF.cyan, radius: 3))
            context.stroke(path, with: .color(locked ? OF.cyan : OF.cyan.opacity(0.85)), style: StrokeStyle(lineWidth: locked ? 3 : 2.2, lineCap: .round))
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// Measured ROI luminance trace (real camera samples, ~10 Hz redraw).
struct SignalTrace: View {
    var points: [TracePoint]
    var low: Double?
    var high: Double?
    var windowSeconds: Double = 3

    var body: some View {
        Canvas { context, size in
            guard let last = points.last else {
                context.draw(Text("No camera samples").font(.system(size: 12)).foregroundColor(OF.displaySecondary),
                             at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let labelWidth: CGFloat = 26
            let plot = CGRect(x: labelWidth, y: 6, width: size.width - labelWidth - 4, height: size.height - 22)
            let lo: Double
            let hi: Double
            if let low, let high, high - low > 1e-6 {
                lo = low - (high - low) * 0.1; hi = high + (high - low) * 0.1
            } else {
                let values = points.map(\.value)
                lo = (values.min() ?? 0) - 0.01; hi = (values.max() ?? 1) + 0.01
            }
            var grid = Path()
            for fraction in [0.0, 0.5, 1.0] {
                let y = plot.maxY - CGFloat(fraction) * plot.height
                grid.move(to: CGPoint(x: plot.minX, y: y)); grid.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
            context.stroke(grid, with: .color(OF.displayText.opacity(0.15)), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
            let calibrated = low != nil && high != nil
            for (fraction, label) in [(0.0, calibrated ? "OFF" : "min"), (1.0, calibrated ? "ON" : "max")] {
                let y = plot.maxY - CGFloat(fraction) * plot.height
                context.draw(Text(label).font(.system(size: 9, design: .monospaced)).foregroundColor(OF.displaySecondary),
                             at: CGPoint(x: labelWidth / 2, y: y))
            }
            let start = last.time - windowSeconds
            let stride = max(1, points.count / 500)
            var path = Path()
            var previousTime: Double?
            var index = 0
            while index < points.count {
                let point = points[index]
                index += stride
                guard point.time >= start else { continue }
                let x = plot.minX + CGFloat((point.time - start) / windowSeconds) * plot.width
                let normalized = min(max((point.value - lo) / max(hi - lo, 1e-9), 0), 1)
                let y = plot.maxY - CGFloat(normalized) * plot.height
                if let previousTime, point.time - previousTime < 0.1 {
                    path.addLine(to: CGPoint(x: x, y: y))
                } else {
                    path.move(to: CGPoint(x: x, y: y)) // visible gap after missing frames
                }
                previousTime = point.time
                let marker = CGRect(x: x - 0.75, y: plot.maxY + 6, width: 1.5, height: 5)
                let color: Color = point.state == .on ? OF.cyan : (point.state == .off ? OF.displayText.opacity(0.3) : OF.warning)
                context.fill(Path(marker), with: .color(color))
            }
            var glow = context
            glow.addFilter(.shadow(color: OF.cyan.opacity(0.9), radius: 3))
            glow.stroke(path, with: .color(OF.cyan), lineWidth: 1.6)
            context.draw(Text("−\(Int(windowSeconds)) s").font(.system(size: 9, design: .monospaced)).foregroundColor(OF.displaySecondary),
                         at: CGPoint(x: plot.minX + 12, y: size.height - 4))
            context.draw(Text("now").font(.system(size: 9, design: .monospaced)).foregroundColor(OF.displaySecondary),
                         at: CGPoint(x: plot.maxX - 10, y: size.height - 4))
        }
        .accessibilityElement()
        .accessibilityLabel("Measured optical signal trace")
        .accessibilityValue(points.last.map { "Latest state \($0.state.rawValue)" } ?? "No samples")
    }
}

/// Planned transmitter command schedule, explicitly labelled as commanded.
struct CommandTrace: View {
    var symbols: [Bool]
    var currentIndex: Int
    var window = 80

    var body: some View {
        Canvas { context, size in
            guard !symbols.isEmpty else { return }
            let start = max(0, min(currentIndex - window / 2, symbols.count - window))
            let end = min(symbols.count, start + window)
            let plot = CGRect(x: 4, y: 8, width: size.width - 8, height: size.height - 16)
            let step = plot.width / CGFloat(max(end - start, 1))
            var path = Path()
            for index in start..<end {
                let x = plot.minX + CGFloat(index - start) * step
                let y = symbols[index] ? plot.minY : plot.maxY
                if index == start { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                path.addLine(to: CGPoint(x: x + step, y: y))
            }
            var glow = context
            glow.addFilter(.shadow(color: OF.cyan.opacity(0.8), radius: 3))
            glow.stroke(path, with: .color(OF.cyan), lineWidth: 1.6)
            if currentIndex > 0 && currentIndex >= start && currentIndex <= end {
                let x = plot.minX + CGFloat(currentIndex - start) * step
                var cursor = Path()
                cursor.move(to: CGPoint(x: x, y: 0)); cursor.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(cursor, with: .color(OF.displayText.opacity(0.7)), lineWidth: 1)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Commanded torch schedule, not a measurement")
    }
}

/// Phase 2 gate for image transfer (layouts described textually, not approved renders).
struct ImageGatePanel: View {
    var transmit: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DisplaySectionHeader(title: transmit ? "TX — Image" : "RX — Image", systemImage: "photo")
            Text(transmit
                 ? "Image transfer needs a calibrated profile from real paired benchmark runs. It unlocks in Phase 2 after you return TEST exports for analysis."
                 : "Image reception unlocks in Phase 2 with a verified, integrity-checked image protocol. No partial or guessed pixels are ever shown.")
                .font(.system(size: 15)).foregroundStyle(OF.displayText).fixedSize(horizontal: false, vertical: true)
            Button {
            } label: {
                Label(transmit ? "CHOOSE PHOTO" : "START RECEIVING", systemImage: transmit ? "photo.on.rectangle" : "dot.radiowaves.left.and.right")
            }
            .buttonStyle(NavyActionButtonStyle(height: 50))
            .disabled(true)
            GateNotice(text: "Available after calibration (Phase 2).", onDisplay: true)
        }
        .padding(16)
        .navyPanel()
    }
}
