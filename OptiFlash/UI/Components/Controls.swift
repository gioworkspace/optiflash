import SwiftUI

/// Primary navy action with a narrow cyan illuminated edge. Touch-down depth
/// and glow change; disabled state is visibly unlit and cannot pretend to work.
struct NavyActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var height: CGFloat = 58

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: height / 2, style: .continuous)
        configuration.label
            .font(.system(size: 20, weight: .semibold))
            .tracking(4)
            .foregroundStyle(isEnabled ? OF.displayText : OF.displayText.opacity(0.45))
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                shape.fill(LinearGradient(colors: isEnabled ? [OF.buttonTop, OF.buttonBottom] : [Color(hex: 0x3A4652), Color(hex: 0x56626C)],
                                          startPoint: .top, endPoint: .bottom))
            )
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), isEnabled ? OF.cyan.opacity(pressed ? 0.6 : 0.95) : OF.inactive.opacity(0.4)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1.6))
            .overlay(alignment: .bottom) {
                if isEnabled {
                    Capsule().fill(OF.cyan.opacity(pressed ? 0.45 : 0.85)).frame(height: 2).padding(.horizontal, 30)
                        .shadow(color: OF.cyan, radius: pressed ? 2 : 6).offset(y: -3)
                }
            }
            .shadow(color: isEnabled ? OF.cyan.opacity(pressed ? 0.15 : 0.35) : .clear, radius: pressed ? 3 : 8, y: 2)
            .scaleEffect(pressed ? 0.98 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: pressed)
    }
}

/// Metal bay with screws holding the primary action, as in references 01/02.
struct ActionBay<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 10) {
            Screw(size: 12)
            content
            Screw(size: 12)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MetalSurface(cornerRadius: 40))
    }
}

/// Raised metal key for secondary actions (share, copy, delete, star...).
struct MetalKeyButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 54

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 20, weight: .regular))
            .foregroundStyle(isEnabled ? OF.navyText : OF.inactive)
            .frame(minWidth: size, minHeight: size * 0.82)
            .background(MetalSurface(cornerRadius: 14, raised: !pressed))
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.6)
            .animation(reduceMotion ? nil : Motion.press, value: pressed)
    }
}

/// Small navy key used on the camera display (LOCK / EXP / zoom).
struct DisplayKeyButtonStyle: ButtonStyle {
    var active = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isEnabled ? (active ? OF.cyan : OF.displayText) : OF.inactive)
            .frame(minWidth: 50, minHeight: 44)
            .background(shape.fill(Color.black.opacity(pressed ? 0.45 : 0.32)))
            .overlay(shape.stroke(active ? OF.cyan.opacity(0.9) : OF.displayText.opacity(0.35), lineWidth: 1))
            .shadow(color: active ? OF.cyan.opacity(0.6) : .clear, radius: 4)
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: pressed)
    }
}

/// Segmented selector on a metal track; the navy selection slides between
/// options (matchedGeometryEffect). Disabled options stay visibly unlit.
struct SegmentedSelector<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        let systemImage: String?
        var enabled = true
        var id: String { title }
    }

    let options: [Option]
    @Binding var selection: Value
    var height: CGFloat = 52
    var fontSize: CGFloat = 16
    var accessibilityLabel: String
    var onChange: ((Value) -> Void)?

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option.value == selection
                Button {
                    guard option.enabled, option.value != selection else { return }
                    withAnimation(Motion.animation(Motion.selection, reduceMotion: reduceMotion)) {
                        selection = option.value
                    }
                    onChange?(option.value)
                } label: {
                    HStack(spacing: 8) {
                        if let icon = option.systemImage {
                            Image(systemName: icon).font(.system(size: fontSize + 2, weight: .regular))
                        }
                        Text(option.title).font(.system(size: fontSize, weight: .semibold)).tracking(2.5)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        if !option.enabled {
                            Image(systemName: "lock.fill").font(.system(size: 10))
                        }
                    }
                    .foregroundStyle(selected ? OF.displayText : (option.enabled ? OF.navyText : OF.inactive))
                    .frame(maxWidth: .infinity, minHeight: height - 8)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(LinearGradient(colors: [OF.buttonTop, OF.buttonBottom], startPoint: .top, endPoint: .bottom))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OF.cyan.opacity(0.7), lineWidth: 1))
                                .overlay(alignment: .bottom) {
                                    Capsule().fill(OF.cyan).frame(height: 2).padding(.horizontal, 18)
                                        .shadow(color: OF.cyan, radius: 4).offset(y: -2)
                                }
                                .matchedGeometryEffect(id: "selection", in: namespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!option.enabled)
                .accessibilityLabel(option.title + (option.enabled ? "" : ", available after calibration"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(minHeight: height)
        .background(MetalSurface(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Metal capsule label for native Menus (system popup is native iOS UI).
struct MetalMenuLabel: View {
    var text: String
    var enabled = true
    var body: some View {
        HStack {
            Text(text).font(.system(size: 16)).foregroundStyle(enabled ? OF.navyText : OF.inactive)
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? OF.navyText : OF.inactive)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(MetalSurface(cornerRadius: 14))
    }
}

/// Field caption in small caps above a control.
struct FieldCaption: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .medium)).tracking(1.4)
            .foregroundStyle(OF.navyText.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Labeled picker built on a native Menu.
struct LabeledMenuPicker<Value: Hashable>: View {
    var caption: String
    var options: [(Value, String)]
    @Binding var selection: Value
    var enabled = true

    var body: some View {
        VStack(spacing: 6) {
            FieldCaption(text: caption)
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button {
                        selection = option.0
                    } label: {
                        if option.0 == selection { Label(option.1, systemImage: "checkmark") } else { Text(option.1) }
                    }
                }
            } label: {
                MetalMenuLabel(text: options.first { $0.0 == selection }?.1 ?? "—", enabled: enabled)
            }
            .disabled(!enabled)
            .accessibilityLabel(caption)
            .accessibilityValue(options.first { $0.0 == selection }?.1 ?? "")
        }
    }
}

/// Metal text field in the reference control style.
struct MetalTextField: View {
    var caption: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .asciiCapable
    var enabled = true

    var body: some View {
        VStack(spacing: 6) {
            FieldCaption(text: caption)
            TextField(caption, text: $text)
                .font(OF.mono(16))
                .foregroundStyle(enabled ? OF.navyText : OF.inactive)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(MetalSurface(cornerRadius: 14, raised: false))
                .disabled(!enabled)
                .accessibilityLabel(caption)
        }
    }
}

/// Wide metal title plate with screws (Archive, Logs, Settings).
struct TitlePlate: View {
    var title: String
    var systemImage: String
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: systemImage).font(.system(size: 26, weight: .regular))
            Text(title).font(.system(size: 28, weight: .semibold)).tracking(8)
        }
        .foregroundStyle(OF.navyText)
        .frame(maxWidth: .infinity, minHeight: 68)
        .background(MetalSurface(cornerRadius: 34))
        .overlay(HStack { Screw(size: 13); Spacer(); Screw(size: 13) }.padding(.horizontal, 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Section header inside a navy settings/detail panel.
struct DisplaySectionHeader: View {
    var title: String
    var systemImage: String
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: systemImage).font(.system(size: 18))
                Text(title.uppercased()).font(.system(size: 17, weight: .medium)).tracking(2.4)
                Spacer()
            }
            .foregroundStyle(OF.displayText)
            Rectangle().fill(LinearGradient(colors: [OF.cyan.opacity(0.9), OF.cyan.opacity(0.1)], startPoint: .leading, endPoint: .trailing))
                .frame(height: 1).shadow(color: OF.cyan, radius: 2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Explanation shown beside gated (Phase 2) controls.
struct GateNotice: View {
    var text: String
    var onDisplay = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.fill").font(.system(size: 12)).padding(.top, 2)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(onDisplay ? OF.displaySecondary : OF.navyText.opacity(0.75))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
