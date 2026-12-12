import OptiFlashCore
import PhotosUI
import SwiftUI
import UIKit

/// Nearest-neighbour render of a tiny grayscale image. Missing pixels (not yet
/// received) are drawn as a checkerboard, never filled in.
struct TinyImageView: View {
    var width: Int
    var height: Int
    var bitsPerPixel: Int
    var levels: [UInt8?]

    var body: some View {
        Canvas { context, size in
            let cell = min(size.width / CGFloat(width), size.height / CGFloat(height))
            let originX = (size.width - cell * CGFloat(width)) / 2
            let originY = (size.height - cell * CGFloat(height)) / 2
            for y in 0..<height {
                for x in 0..<width {
                    let index = y * width + x
                    let rect = CGRect(x: originX + CGFloat(x) * cell, y: originY + CGFloat(y) * cell,
                                      width: cell + 0.5, height: cell + 0.5)
                    if index < levels.count, let level = levels[index] {
                        let gray = TinyImage.gray(level: level, bitsPerPixel: bitsPerPixel)
                        context.fill(Path(rect), with: .color(Color(white: gray)))
                    } else {
                        let dark = (x + y) % 2 == 0
                        context.fill(Path(rect), with: .color(Color(white: dark ? 0.22 : 0.3)))
                    }
                }
            }
        }
        .aspectRatio(CGFloat(width) / CGFloat(max(height, 1)), contentMode: .fit)
        .accessibilityLabel("\(width) by \(height) pixel image")
    }
}

/// Symbol-rate picker shared by both phones; they must match.
struct MessageRatePicker: View {
    @EnvironmentObject private var benchmark: BenchmarkController
    var body: some View {
        LabeledMenuPicker(caption: "Speed (both phones)", options: BenchmarkController.messageRates.map { rate in
            (rate, rate == 10 ? "10 /s · recommended" : "\(rate) /s · faster, less reliable")
        }, selection: $benchmark.messageRate, enabled: !benchmark.isActive)
    }
}

enum ImageConverter {
    /// Centre-cropped (aspect fill), orientation-correct grayscale luminance.
    static func luma(from image: UIImage, size: Int) -> [Double]? {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.translateBy(x: 0, y: CGFloat(size))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        let scale = max(CGFloat(size) / image.size.width, CGFloat(size) / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: (CGFloat(size) - drawSize.width) / 2, y: (CGFloat(size) - drawSize.height) / 2,
                              width: drawSize.width, height: drawSize.height))
        UIGraphicsPopContext()
        guard let data = context.data else { return nil }
        let pointer = data.bindMemory(to: UInt8.self, capacity: size * size)
        return (0..<(size * size)).map { Double(pointer[$0]) / 255 }
    }
}

/// Transmit button + progress shared by text and image sends.
struct MessageTransmitBay: View {
    var content: OpticalContent?
    var summary: String
    @EnvironmentObject private var benchmark: BenchmarkController
    @State private var showSafety = false

    var body: some View {
        let blockers = benchmark.messageTransmitBlockers(content)
        let sending = benchmark.isActive && benchmark.sessionKind == .message && benchmark.activeRole == .transmitter
        VStack(spacing: 8) {
            if sending {
                let fraction = benchmark.txMessageSymbols > 0
                    ? Double(benchmark.txProgress.symbolIndex) / Double(benchmark.txMessageSymbols) : 0
                VStack(spacing: 6) {
                    HStack {
                        Text("SENDING BY LIGHT").font(.system(size: 13, weight: .semibold)).tracking(1.5)
                        Spacer()
                        Text("\(Int(fraction * 100))%").font(OF.mono(14))
                    }
                    ProgressView(value: min(max(fraction, 0), 1)).tint(OF.cyan)
                    Text("Keep both phones still. Progress is the flash schedule, not delivery.")
                        .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(OF.displayText)
                .padding(14)
                .navyPanel()
            }
            ActionBay {
                Button {
                    if sending { benchmark.stop(.userStop) } else { showSafety = true }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: sending ? "stop.fill" : "rays").font(.system(size: 22))
                        Rectangle().fill(OF.displayText.opacity(0.3)).frame(width: 1, height: 26)
                        Text(sending ? "STOP" : "TRANSMIT")
                    }
                }
                .buttonStyle(NavyActionButtonStyle())
                .disabled(!sending && !blockers.isEmpty)
                .accessibilityHint(sending ? "Stops the flash immediately" : (blockers.first ?? "Opens the safety confirmation"))
            }
            if !sending, !blockers.isEmpty, content != nil {
                ForEach(blockers, id: \.self) { blocker in
                    Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(OF.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let outcome = benchmark.txMessageOutcome, !sending {
                Label(outcome, systemImage: "info.circle").font(.system(size: 13)).foregroundStyle(OF.navyText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $showSafety) {
            SafetySheet(onArm: {
                showSafety = false
                if let content { benchmark.startMessageTransmit(content) }
            }, summary: summary, blockersOverride: blockers)
        }
    }
}

/// TX IMAGE: pick a local photo, shrink it to a tiny grayscale image and send it.
struct ImageTransmitPanel: View {
    @EnvironmentObject private var benchmark: BenchmarkController
    @State private var item: PhotosPickerItem?
    @State private var source: UIImage?
    // 16×16, 4 grays: about 102 s at 10/s, well inside the message flash limit at either speed.
    @State private var size = 16
    @State private var bitsPerPixel = 2
    @State private var loadError: String?
    @State private var tiny: TinyImage?

    private func recompute() {
        guard let source, let luma = ImageConverter.luma(from: source, size: size) else { tiny = nil; return }
        tiny = TinyImage.quantize(luma: luma, width: size, height: size, bitsPerPixel: bitsPerPixel)
    }

    /// " · too long" when that size/gray choice cannot be sent within the
    /// message flash limit at this speed (the picker still allows it; the
    /// transmit button explains why it is blocked).
    static func fitNote(size: Int, bitsPerPixel: Int, rate: Int) -> String {
        let bytes = 1 + 3 + (size * size * bitsPerPixel + 7) / 8
        let estimate = MessageEstimate(contentBytes: bytes, symbolRate: rate, lineCode: .nrz)
        return estimate.fitsSafetyLimit ? " · \(Int(estimate.seconds.rounded(.up))) s" : " · too long"
    }

    /// Keeps a small working copy so conversions stay cheap.
    private static func downscaled(_ image: UIImage, maxSide: CGFloat = 512) -> UIImage {
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        guard scale < 1 else { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    var body: some View {
        let image = tiny
        let estimate = image.map {
            MessageEstimate(contentBytes: OpticalContent.image($0).serialized().count, symbolRate: benchmark.messageRate,
                            lineCode: benchmark.messageLineCode)
        }
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(spacing: 6) {
                    Text("ORIGINAL").font(.system(size: 11, weight: .medium)).tracking(1.2)
                    Group {
                        if let source {
                            Image(uiImage: source).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").font(.system(size: 34)).foregroundStyle(OF.displaySecondary)
                        }
                    }
                    .frame(width: 130, height: 130).clipped()
                    .background(Color.black.opacity(0.3))
                }
                VStack(spacing: 6) {
                    Text("WHAT WILL BE SENT").font(.system(size: 11, weight: .medium)).tracking(1.2)
                    Group {
                        if let image {
                            TinyImageView(width: image.width, height: image.height, bitsPerPixel: image.bitsPerPixel,
                                          levels: image.levels.map { Optional($0) })
                        } else {
                            Color.black.opacity(0.3)
                        }
                    }
                    .frame(width: 130, height: 130)
                }
            }
            .foregroundStyle(OF.displayText)
            .frame(maxWidth: .infinity)
            .padding(14)
            .navyPanel()

            PhotosPicker(selection: $item, matching: .images) {
                Label(source == nil ? "CHOOSE PHOTO" : "CHANGE PHOTO", systemImage: "photo.on.rectangle")
                    .font(.system(size: 15, weight: .semibold)).tracking(1.5)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(MetalKeyButtonStyle())
            .disabled(benchmark.isActive)
            if let loadError {
                Text(loadError).font(.system(size: 13)).foregroundStyle(OF.warning)
            }
            HStack(spacing: 10) {
                LabeledMenuPicker(caption: "Size", options: TinyImage.supportedSizes.map { candidate in
                    (candidate, "\(candidate)×\(candidate)" + Self.fitNote(size: candidate, bitsPerPixel: bitsPerPixel, rate: benchmark.messageRate))
                }, selection: $size, enabled: !benchmark.isActive)
                LabeledMenuPicker(caption: "Grays", options: [(1, "2 (B/W)"), (2, "4"), (4, "16")].map { option in
                    (option.0, option.1 + Self.fitNote(size: size, bitsPerPixel: option.0, rate: benchmark.messageRate))
                }, selection: $bitsPerPixel, enabled: !benchmark.isActive)
            }
            MessageRatePicker()
            if let estimate {
                EstimateLine(estimate: estimate)
            }
            MessageTransmitBay(content: image.map { .image($0) },
                               summary: estimate.map { String(format: "Image %d×%d · %d grays · %d packets · %.0f s at %d/s", size, size, 1 << bitsPerPixel, $0.packets, $0.seconds, benchmark.messageRate) } ?? "")
        }
        .onChange(of: size) { _, _ in recompute() }
        .onChange(of: bitsPerPixel) { _, _ in recompute() }
        .onChange(of: item) { _, newItem in
            guard let newItem else { return }
            Task {
                do {
                    if let data = try await newItem.loadTransferable(type: Data.self), let picked = UIImage(data: data) {
                        source = Self.downscaled(picked)
                        loadError = nil
                        recompute()
                    } else {
                        loadError = "That photo could not be loaded (it may be cloud-only)."
                    }
                } catch {
                    loadError = "That photo could not be loaded: \(error.localizedDescription)"
                }
            }
        }
    }
}

struct EstimateLine: View {
    var estimate: MessageEstimate
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: estimate.fitsSafetyLimit ? "clock" : "exclamationmark.triangle")
            Text(String(format: "%d bytes · %d packet%@ · %.0f s of flashing", estimate.contentBytes, estimate.packets,
                        estimate.packets == 1 ? "" : "s", estimate.seconds))
            Spacer(minLength: 0)
        }
        .font(OF.mono(13))
        .foregroundStyle(estimate.fitsSafetyLimit ? OF.navyText : OF.warning)
        .accessibilityElement(children: .combine)
    }
}

/// RX: listens for a light message and shows only verified content. Text
/// and image use the same receiver; the content kind comes from the message.
struct MessageReceivePanel: View {
    @EnvironmentObject private var benchmark: BenchmarkController
    @EnvironmentObject private var camera: CameraController

    var body: some View {
        let receiving = benchmark.isActive && benchmark.sessionKind == .message && benchmark.activeRole == .receiver
        let message = benchmark.rxMessage
        VStack(spacing: 12) {
            receivedContent(message, receiving: receiving)
            MessageRatePicker()
            HStack(spacing: 10) {
                Button {
                    if case .text(let text)? = message?.content { UIPasteboard.general.string = text }
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(MetalKeyButtonStyle())
                    .disabled({ if case .text? = message?.content { return false } else { return true } }())
                    .accessibilityLabel("Copy received text")
                Button { benchmark.clearReceivedMessage() } label: { Image(systemName: "trash") }
                    .buttonStyle(MetalKeyButtonStyle())
                    .disabled(receiving || message == nil)
                    .accessibilityLabel("Clear received message")
                Rectangle().fill(OF.silverShadow).frame(width: 1, height: 40).accessibilityHidden(true)
                Button {
                    if receiving { benchmark.stop(.userStop) } else { benchmark.startMessageReceive() }
                } label: {
                    Label(receiving ? "STOP RECEIVING" : "START RECEIVING", systemImage: receiving ? "stop.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold)).tracking(2)
                }
                .buttonStyle(NavyActionButtonStyle(height: 50))
                .disabled(!receiving && !benchmark.messageReceiveBlockers().isEmpty)
            }
            if !receiving, let blocker = benchmark.messageReceiveBlockers().first {
                Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(OF.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Put the sender's flash right in the middle of the target box and tap LOCK (rest both phones on something steady). Then start receiving, and the sender presses TRANSMIT. Both phones must use the same speed.")
                .font(.system(size: 12)).foregroundStyle(OF.navyText.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func receivedContent(_ message: MessageAssembler?, receiving: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RECEIVED").font(.system(size: 14, weight: .medium)).tracking(1.6)
                Spacer()
                Text(statusLine(message, receiving: receiving)).font(OF.mono(12))
                    .foregroundStyle(message?.isComplete == true ? OF.success : OF.displaySecondary)
            }
            if let message, let partial = message.partialImage {
                TinyImageView(width: partial.width, height: partial.height, bitsPerPixel: partial.bitsPerPixel, levels: partial.levels)
                    .frame(maxWidth: .infinity, maxHeight: 220)
            } else if let message, message.totalPackets > 0, let text = message.partialText {
                Text(text).font(OF.mono(16)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
            } else {
                Text(receiving ? "Listening… nothing verified yet." : "No message yet.")
                    .font(OF.mono(15)).foregroundStyle(OF.displaySecondary)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
            }
            if let message, message.crcFailures + message.erasures > 0 {
                Text("\(message.crcFailures + message.erasures) damaged packet(s) rejected — not shown.")
                    .font(.system(size: 12)).foregroundStyle(OF.warning)
            }
            if let message, message.totalPackets > 0, !message.isComplete {
                Text("Parts missing? Keep receiving and ask the sender to press TRANSMIT again with the same message — the gaps fill in.")
                    .font(.system(size: 12)).foregroundStyle(OF.displaySecondary)
            }
            if let outcome = benchmark.rxMessageOutcome, !receiving {
                Text(outcome).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(message?.isComplete == true ? OF.success : OF.warning)
            }
        }
        .foregroundStyle(OF.displayText)
        .padding(14)
        .navyPanel()
    }

    private func statusLine(_ message: MessageAssembler?, receiving: Bool) -> String {
        guard let message, message.totalPackets > 0 else {
            return receiving ? camera.snapshot.status.rawValue.lowercased() : ""
        }
        if message.isComplete { return "✓ verified \(message.totalPackets)/\(message.totalPackets)" }
        return "\(message.receivedPackets)/\(message.totalPackets) parts"
    }
}
