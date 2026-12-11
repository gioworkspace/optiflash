import SwiftUI

/// Design tokens sampled from the approved references (design/UI_SPEC.md).
enum OF {
    static let ivory = Color(hex: 0xDDDAD5)
    static let silverHighlight = Color(hex: 0xF5F4F1)
    static let silverShadow = Color(hex: 0xA9A9A6)
    static let navyText = Color(hex: 0x102338)
    static let displayTop = Color(hex: 0x102233)
    static let displayBottom = Color(hex: 0x203748)
    static let buttonTop = Color(hex: 0x062344)
    static let buttonBottom = Color(hex: 0x0B5585)
    static let cyan = Color(hex: 0x30DDF7)
    static let displayText = Color(hex: 0xEFF7FF)
    static let success = Color(hex: 0x2C9F65)
    static let warning = Color(hex: 0xB57920)
    static let error = Color(hex: 0xB64042)
    static let inactive = Color(hex: 0x92999D)
    static let displaySecondary = Color(hex: 0xEFF7FF).opacity(0.62)

    static let panelRadius: CGFloat = 16
    static let controlRadius: CGFloat = 12

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Wide-tracked caps label used on plates and buttons.
    static func plateLabel(_ size: CGFloat = 13, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Motion defaults from VISUAL_AND_MOTION_CONTRACT.md, collapsed under Reduce Motion.
enum Motion {
    static let dial = Animation.spring(response: 0.28, dampingFraction: 1.0)
    static let selection = Animation.easeOut(duration: 0.2)
    static let content = Animation.easeInOut(duration: 0.22)
    static let press = Animation.easeOut(duration: 0.12)

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

enum Haptics {
    static func selection(enabled: Bool) {
        guard enabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func commit(enabled: Bool) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
