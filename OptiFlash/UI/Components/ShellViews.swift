import SwiftUI

/// Shared brand header: supplied BrandPlate artwork plus a locally generated
/// unit ID (never a fake hardware serial).
struct HeaderView: View {
    var unitID: String

    var body: some View {
        HStack(spacing: 12) {
            Image("BrandPlate")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .blendMode(.multiply)
                .frame(maxWidth: 250)
                .accessibilityLabel("OptiFlash optical communicator")
            Rectangle().fill(OF.silverShadow).frame(width: 1, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("OF · LOCAL").font(OF.mono(12))
                Text("UNIT ID").font(OF.mono(12)).tracking(1.5)
                Text(unitID).font(OF.mono(13, weight: .medium))
            }
            .foregroundStyle(OF.navyText)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Local unit ID \(unitID)")
            Spacer(minLength: 0)
            SlashMark().frame(width: 34, height: 26).accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MetalSurface(cornerRadius: 22))
    }
}

/// The cyan double slash accent from the references, drawn natively.
struct SlashMark: View {
    var body: some View {
        Canvas { context, size in
            for i in 0..<2 {
                let x = CGFloat(i) * size.width * 0.42
                var path = Path()
                path.move(to: CGPoint(x: x + size.width * 0.38, y: 0))
                path.addLine(to: CGPoint(x: x + size.width * 0.58, y: 0))
                path.addLine(to: CGPoint(x: x + size.width * 0.2, y: size.height))
                path.addLine(to: CGPoint(x: x, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: [OF.cyan, OF.buttonBottom]),
                                                         startPoint: CGPoint(x: x + size.width * 0.5, y: 0),
                                                         endPoint: CGPoint(x: x, y: size.height)))
            }
        }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case operate, archive, logs, settings
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var systemImage: String {
        switch self {
        case .operate: return "antenna.radiowaves.left.and.right"
        case .archive: return "folder"
        case .logs: return "chart.bar"
        case .settings: return "gearshape"
        }
    }
}

/// Persistent four-tab metal navigation with an animated cyan underline.
struct TabBarView: View {
    var selection: AppTab
    var onSelect: (AppTab) -> Void
    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(AppTab.allCases.enumerated()), id: \.element) { index, tab in
                if index > 0 {
                    Rectangle().fill(OF.silverShadow.opacity(0.7)).frame(width: 1, height: 40).accessibilityHidden(true)
                }
                let selected = tab == selection
                Button { onSelect(tab) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: tab.systemImage).font(.system(size: 24, weight: .regular))
                            .foregroundStyle(selected ? OF.buttonBottom : OF.navyText)
                            .shadow(color: selected ? OF.cyan.opacity(0.6) : .clear, radius: 4)
                        Text(tab.title).font(.system(size: 13, weight: .medium)).tracking(1.6)
                            .foregroundStyle(OF.navyText).lineLimit(1).minimumScaleFactor(0.7)
                        ZStack {
                            Capsule().fill(Color.clear).frame(height: 3)
                            if selected {
                                Capsule().fill(OF.cyan).frame(width: 64, height: 3)
                                    .shadow(color: OF.cyan, radius: 4)
                                    .matchedGeometryEffect(id: "tabUnderline", in: namespace)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue.capitalized)
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(MetalSurface(cornerRadius: 30))
        .animation(Motion.animation(Motion.selection, reduceMotion: reduceMotion), value: selection)
    }
}

enum DialMode: Int, CaseIterable, Identifiable {
    case tx = 0, test = 1, rx = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .tx: return "TX"
        case .test: return "TEST"
        case .rx: return "RX"
        }
    }
    var accessibilityName: String {
        switch self {
        case .tx: return "Transmit"
        case .test: return "Test"
        case .rx: return "Receive"
        }
    }
    /// Knob rotation measured from the supplied endpoint artwork relative to
    /// RotaryKnobTest (cyan lamp centroid at -55°, -2°, +52°).
    var knobAngle: Double {
        switch self {
        case .tx: return -53
        case .test: return 0
        case .rx: return 54
        }
    }
    var endpointAsset: String {
        switch self {
        case .tx: return "RotaryKnobTX"
        case .test: return "RotaryKnobTest"
        case .rx: return "RotaryKnobRX"
        }
    }
}

/// Physical three-position rotary selector. One consistent knob base
/// (RotaryKnobTest) rotates about its true pivot; at rest the matching
/// endpoint artwork is shown. Only the selected detent is illuminated.
struct DialPanel: View {
    var mode: DialMode
    var onRequest: (DialMode) -> Void

    @State private var angle: Double = 0
    @State private var settled = true
    @State private var dragStartAngle: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            sideLabel(.tx, subtitle: "(TRANSMIT)")
            VStack(spacing: 2) {
                Button { onRequest(.test) } label: {
                    Text("TEST").font(.system(size: 20, weight: .semibold)).tracking(1.5)
                        .foregroundStyle(OF.navyText)
                        .frame(minWidth: 64, minHeight: 30)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                knob
            }
            sideLabel(.rx, subtitle: "(RECEIVE)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(MetalSurface(cornerRadius: 22))
        .screwCorners(inset: 12)
        .onAppear { angle = mode.knobAngle }
        .onChange(of: mode) { _, newMode in rotate(to: newMode) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mode selector")
        .accessibilityValue(mode.accessibilityName)
        .accessibilityHint("Swipe up or down to change between transmit, test and receive")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if let next = DialMode(rawValue: mode.rawValue + 1) { onRequest(next) }
            case .decrement: if let previous = DialMode(rawValue: mode.rawValue - 1) { onRequest(previous) }
            @unknown default: break
            }
        }
    }

    private func sideLabel(_ target: DialMode, subtitle: String) -> some View {
        Button { onRequest(target) } label: {
            VStack(spacing: 4) {
                Text(target.title).font(.system(size: 28, weight: .semibold))
                Text(subtitle).font(.system(size: 13, weight: .regular)).tracking(1.2)
                StatusLamp(lit: mode == target && settled).padding(.top, 10)
            }
            .foregroundStyle(OF.navyText)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var knob: some View {
        ZStack {
            DialArc(lit: mode, settled: settled).frame(width: 196, height: 70).offset(y: -52)
            ZStack {
                Image("RotaryKnobTest").resizable().scaledToFit()
                    .rotationEffect(.degrees(angle))
                    .opacity(settled ? 0 : 1)
                Image(mode.endpointAsset).resizable().scaledToFit()
                    .opacity(settled ? 1 : 0)
            }
            .frame(width: 150, height: 150)
            .contentShape(Circle())
            .gesture(dragGesture)
            .onTapGesture {
                let next = DialMode(rawValue: (mode.rawValue + 1) % 3) ?? .test
                onRequest(next)
            }
        }
        .frame(width: 160, height: 150)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                if dragStartAngle == nil { dragStartAngle = angle; settled = false }
                let proposed = (dragStartAngle ?? 0) + Double(value.translation.width) * 0.6
                angle = min(max(proposed, DialMode.tx.knobAngle), DialMode.rx.knobAngle)
            }
            .onEnded { _ in
                dragStartAngle = nil
                let nearest = DialMode.allCases.min { abs($0.knobAngle - angle) < abs($1.knobAngle - angle) } ?? mode
                // Spring back to the current detent; if the parent accepts the
                // request, onChange(of: mode) redirects the rotation to the new
                // detent. A refused request (session active) leaves it here.
                rotate(to: mode)
                if nearest != mode { onRequest(nearest) }
            }
    }

    private func rotate(to target: DialMode) {
        if reduceMotion {
            angle = target.knobAngle
            settled = true
            return
        }
        settled = false
        withAnimation(Motion.dial) {
            angle = target.knobAngle
        } completion: {
            settled = true
        }
    }
}

/// Scale arc above the knob with end ticks and the TEST tick; the segment
/// toward the active detent glows cyan.
struct DialArc: View {
    var lit: DialMode
    var settled: Bool
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height + 30)
            let radius = size.height + 6
            func point(_ degrees: Double, _ r: CGFloat) -> CGPoint {
                let radians = (degrees - 90) * .pi / 180
                return CGPoint(x: center.x + r * cos(radians), y: center.y + r * sin(radians))
            }
            var arc = Path()
            arc.addArc(center: center, radius: radius, startAngle: .degrees(-90 - 55), endAngle: .degrees(-90 + 55), clockwise: false)
            context.stroke(arc, with: .color(OF.navyText.opacity(0.85)), lineWidth: 1.6)
            for degrees in [-55.0, 0, 55] {
                var tick = Path()
                tick.move(to: point(degrees, radius - 7))
                tick.addLine(to: point(degrees, radius + 6))
                context.stroke(tick, with: .color(OF.navyText), lineWidth: 1.6)
            }
            if settled {
                let span: (Double, Double)
                switch lit {
                case .tx: span = (-55, -20)
                case .test: span = (-22, 22)
                case .rx: span = (20, 55)
                }
                var glow = Path()
                glow.addArc(center: center, radius: radius, startAngle: .degrees(span.0 - 90), endAngle: .degrees(span.1 - 90), clockwise: false)
                context.addFilter(.shadow(color: OF.cyan, radius: 5))
                context.stroke(glow, with: .color(OF.cyan), lineWidth: 2.4)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
