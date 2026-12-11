import SwiftUI

/// Brushed silver/ivory raised surface derived from SilverMaterialSample
/// (tiled at low opacity as a texture, never stretched) plus native gradients.
struct MetalSurface: View {
    var cornerRadius: CGFloat = OF.panelRadius
    var raised = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(colors: [OF.silverHighlight, Color(hex: 0xE4E2DE), Color(hex: 0xCFCDC9)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                Image("SilverMaterialSample")
                    .resizable(resizingMode: .tile)
                    .opacity(0.32)
                    .blendMode(.multiply)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.95), OF.silverShadow.opacity(0.9)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
            )
            .overlay(
                shape.inset(by: 2).stroke(Color.white.opacity(0.35), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(raised ? 0.22 : 0.08), radius: raised ? 4 : 1.5, x: 0, y: raised ? 3 : 1)
    }
}

/// Recessed navy LCD surface derived from NavyDisplaySample (tiled texture)
/// with a metallic bezel and an optional restrained cyan lower edge.
struct NavyDisplaySurface: View {
    var cornerRadius: CGFloat = OF.panelRadius
    var glow = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(LinearGradient(colors: [OF.displayTop, OF.displayBottom], startPoint: .top, endPoint: .bottom))
            .overlay(
                Image("NavyDisplaySample")
                    .resizable(resizingMode: .tile)
                    .opacity(0.28)
                    .blendMode(.overlay)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            )
            .overlay(
                shape.inset(by: 1.5).stroke(Color.black.opacity(0.45), lineWidth: 1.5).blur(radius: 1.2).clipShape(shape)
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: [OF.silverShadow, .white, OF.silverShadow],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 2.2)
            )
            .overlay(alignment: .bottom) {
                if glow {
                    Capsule().fill(OF.cyan.opacity(0.75)).frame(height: 1.5).padding(.horizontal, 22)
                        .shadow(color: OF.cyan.opacity(0.8), radius: 4).offset(y: -2)
                }
            }
            .shadow(color: .black.opacity(0.2), radius: 3, x: 0, y: 2)
    }
}

/// Ivory page background derived from IvoryMaterialSample.
struct IvoryBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(hex: 0xE6E4E0), OF.ivory, Color(hex: 0xD2CFCA)], startPoint: .top, endPoint: .bottom)
            .overlay(Image("IvoryMaterialSample").resizable(resizingMode: .tile).opacity(0.25).blendMode(.multiply))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// Recessed cross-head screw drawn natively to match the reference plates.
struct Screw: View {
    var size: CGFloat = 11
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [.white, Color(hex: 0xB9B8B4), Color(hex: 0x7E7E7B)],
                                         center: .topLeading, startRadius: 0, endRadius: size))
            Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.6)
            Path { p in
                p.move(to: CGPoint(x: size * 0.28, y: size / 2)); p.addLine(to: CGPoint(x: size * 0.72, y: size / 2))
                p.move(to: CGPoint(x: size / 2, y: size * 0.28)); p.addLine(to: CGPoint(x: size / 2, y: size * 0.72))
            }.stroke(Color.black.opacity(0.55), lineWidth: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: .white.opacity(0.7), radius: 0.5, x: 0, y: 0.6)
        .accessibilityHidden(true)
    }
}

struct ScrewCorners: ViewModifier {
    var inset: CGFloat = 10
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { geo in
                let s: CGFloat = 11
                Screw(size: s).position(x: inset + s / 2, y: inset + s / 2)
                Screw(size: s).position(x: geo.size.width - inset - s / 2, y: inset + s / 2)
                Screw(size: s).position(x: inset + s / 2, y: geo.size.height - inset - s / 2)
                Screw(size: s).position(x: geo.size.width - inset - s / 2, y: geo.size.height - inset - s / 2)
            }
            .allowsHitTesting(false)
        }
    }
}

extension View {
    func metalPanel(cornerRadius: CGFloat = OF.panelRadius, raised: Bool = true) -> some View {
        background(MetalSurface(cornerRadius: cornerRadius, raised: raised))
    }

    func navyPanel(cornerRadius: CGFloat = OF.panelRadius, glow: Bool = false) -> some View {
        background(NavyDisplaySurface(cornerRadius: cornerRadius, glow: glow))
    }

    func screwCorners(inset: CGFloat = 10) -> some View { modifier(ScrewCorners(inset: inset)) }
}

/// Illuminated indicator lamp: cyan when lit, dark metal otherwise.
struct StatusLamp: View {
    var lit: Bool
    var color: Color = OF.cyan
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [OF.silverShadow, .white], startPoint: .top, endPoint: .bottom))
                .frame(width: size + 6, height: size + 6)
            Circle()
                .fill(lit
                      ? AnyShapeStyle(RadialGradient(colors: [.white, color, color.opacity(0.7)], center: .center, startRadius: 0, endRadius: size / 2))
                      : AnyShapeStyle(RadialGradient(colors: [Color(hex: 0x9A9EA0), Color(hex: 0x3C4044)], center: .topLeading, startRadius: 0, endRadius: size)))
                .frame(width: size, height: size)
                .shadow(color: lit ? color.opacity(0.9) : .clear, radius: lit ? 7 : 0)
        }
        .accessibilityHidden(true)
    }
}

/// Small live/state chip used on display headers.
struct StateChip: View {
    var text: String
    var lit: Bool
    var color: Color = OF.cyan
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(lit ? color : OF.inactive).frame(width: 8, height: 8)
                .shadow(color: lit ? color : .clear, radius: 3)
            Text(text).font(OF.plateLabel(12)).tracking(1.5).foregroundStyle(OF.displayText)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.25)))
        .overlay(Capsule().stroke(lit ? color.opacity(0.6) : OF.inactive.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
