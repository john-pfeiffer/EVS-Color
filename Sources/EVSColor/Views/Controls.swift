import EVSColorCore
import SwiftUI

/// A titled group of controls in the inspector. Its Reset is always there, and comes
/// alive once something in the group has been changed, so a glance down the panel shows
/// which groups have been touched.
struct InspectorSection<Content: View>: View {
    let title: String
    var isModified: Bool
    var onReset: (() -> Void)?
    private let content: () -> Content

    init(_ title: String, isModified: Bool = false, onReset: (() -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.isModified = isModified
        self.onReset = onReset
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x1) {
            HStack(spacing: Theme.Space.x2) {
                Text(title)
                    .font(Theme.Typography.labelStrong)
                    .foregroundStyle(Theme.Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let onReset {
                    Button("Reset", action: onReset)
                        .evsButtonStyle(EVSButtonStyle(kind: .quiet, size: .small))
                        .disabled(!isModified)
                        .accessibilityLabel("Reset \(title)")
                        // The button's own padding would set its word in from the
                        // column of values below; this lines the word up with them.
                        .padding(.trailing, -Theme.Space.x2)
                }
            }
            .frame(height: Theme.Size.control)
            content()
        }
        .padding(.horizontal, Theme.Space.x4)
        .padding(.top, Theme.Space.x2)
        .padding(.bottom, Theme.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairline(.bottom)
    }
}

/// A label on the left with a control filling the rest of the row.
struct LabeledRow<Content: View>: View {
    let title: String
    private let content: () -> Content
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            Text(title)
                .font(Theme.Typography.body)
                .foregroundStyle(isEnabled ? Theme.Palette.textSecondary : Theme.Palette.textDisabled)
                .lineLimit(1)
                .frame(width: Theme.Size.rowLabel, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: Theme.Size.control)
    }
}

/// One adjustment: name, slider and value. Double-click any of the three to reset it.
/// A whole drag is recorded as a single undo step.
struct GradeSlider: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var defaultValue: Double = 0
    var decimals = 0
    /// How the value is written, where that is not as the number it is.
    var format: ((Double) -> String)?

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            Text(title)
                .font(Theme.Typography.body)
                .foregroundStyle(isEnabled ? Theme.Palette.textSecondary : Theme.Palette.textDisabled)
                .lineLimit(1)
                .frame(width: Theme.Size.rowLabel, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: reset)
            EVSSlider(
                value: $value,
                range: range,
                // A setting that goes both ways fills from its neutral point.
                origin: range.lowerBound < 0 && range.upperBound > 0 ? 0 : nil,
                accessibilityLabel: title,
                onEditingChanged: { editing in
                    if editing {
                        model.beginInteraction()
                    } else {
                        model.endInteraction()
                    }
                },
                onReset: reset)
            Text(formatted)
                .font(Theme.Typography.value)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .frame(width: Theme.Size.rowValue, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: reset)
        }
        .frame(height: Theme.Size.row)
    }

    private func reset() {
        value = defaultValue
    }

    private var valueColor: Color {
        if !isEnabled {
            return Theme.Palette.textDisabled
        }
        return value == defaultValue ? Theme.Palette.textQuiet : Theme.Palette.textPrimary
    }

    private var formatted: String {
        if let format {
            return format(value)
        }
        let text = String(format: "%.\(decimals)f", value)
        // Avoid showing "-0".
        return Double(text) == 0 ? String(format: "%.\(decimals)f", 0.0) : text
    }
}

/// A colour wheel: drag the puck towards a colour to tint that tonal range, double-click
/// to centre it. With keyboard focus the arrow keys move the puck. The slider underneath
/// is the brightness of the range.
struct ColorWheelControl: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isBehindModal) private var behindModal
    let title: String
    @Binding var wheel: ColorWheel
    @State private var dragStart: ColorWheel?
    @State private var hovering = false
    @FocusState private var keyboardFocused: Bool

    static let size: CGFloat = 88

    private static let hueColors: [Color] = stride(from: 0.0, through: 1.0, by: 1.0 / 12.0).map {
        // SwiftUI's angles run clockwise on screen; hue runs counter-clockwise on the wheel.
        Color(hue: 1 - $0, saturation: 0.85, brightness: 0.9)
    }

    var body: some View {
        let size = Self.size
        let dragging = dragStart != nil
        let puck = CGSize(width: CGFloat(wheel.x) * size / 2, height: CGFloat(-wheel.y) * size / 2)
        VStack(spacing: Theme.Space.x1) {
            Text(title)
                .font(Theme.Typography.small)
                .foregroundStyle(isEnabled ? Theme.Palette.textTertiary : Theme.Palette.textDisabled)
            ZStack {
                // Colour only towards the rim: the middle, where the puck rests, is neutral.
                Circle()
                    .fill(AngularGradient(gradient: Gradient(colors: Self.hueColors), center: .center))
                    .opacity(isEnabled ? 0.8 : 0.15)
                Circle()
                    .fill(RadialGradient(
                        colors: [Theme.Palette.surface, Theme.Palette.surface.opacity(0.9), Theme.Palette.surface.opacity(0)],
                        center: .center, startRadius: 0, endRadius: size / 2))
                Circle()
                    .strokeBorder(hovering || dragging ? Theme.Palette.ringStrong : Theme.Palette.ring, lineWidth: 1)
                Circle()
                    .fill(Theme.Palette.textDisabled)
                    .frame(width: 3, height: 3)
                Circle()
                    .fill(Color.white.opacity(dragging ? 0.18 : hovering && isEnabled ? 0.10 : 0))
                    .frame(width: 20, height: 20)
                    .offset(puck)
                Circle()
                    .fill(isEnabled ? Theme.Palette.active : Theme.Palette.textDisabled)
                    .frame(width: 10, height: 10)
                    .shadow(color: Color.black.opacity(0.5), radius: 1.5, x: 0, y: 1)
                    .offset(puck)
            }
            .frame(width: size, height: size)
            .overlay {
                if keyboardFocused {
                    FocusRing(shape: Circle())
                }
            }
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        if dragStart == nil {
                            dragStart = wheel
                            model.beginInteraction()
                        }
                        guard let start = dragStart else { return }
                        // Half-speed movement makes small corrections easy to place.
                        var x = start.x + Double(drag.translation.width / (size / 2)) * 0.5
                        var y = start.y - Double(drag.translation.height / (size / 2)) * 0.5
                        let radius = (x * x + y * y).squareRoot()
                        if radius > 1 {
                            x /= radius
                            y /= radius
                        }
                        wheel = ColorWheel(x: x, y: y, level: start.level)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        model.endInteraction()
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                wheel = ColorWheel(x: 0, y: 0, level: wheel.level)
            })
            .focusable(isEnabled && !behindModal, interactions: .activate)
            .focused($keyboardFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow]) { press in
                let step = press.modifiers.contains(.shift) ? 0.1 : 0.02
                var x = wheel.x
                var y = wheel.y
                switch press.key {
                case .leftArrow: x -= step
                case .rightArrow: x += step
                case .downArrow: y -= step
                default: y += step
                }
                let radius = (x * x + y * y).squareRoot()
                if radius > 1 {
                    x /= radius
                    y /= radius
                }
                model.beginInteraction()
                wheel = ColorWheel(x: x, y: y, level: wheel.level)
                model.endInteraction()
                return .handled
            }
            .tracksKeyboardFocus(keyboardFocused)
            .accessibilityElement()
            .accessibilityLabel("\(title) tint")
            .accessibilityValue(wheel.x == 0 && wheel.y == 0 ? "None" : "Set")
            EVSSlider(
                value: $wheel.level,
                range: -100...100,
                origin: 0,
                compact: true,
                accessibilityLabel: "\(title) brightness",
                onEditingChanged: { editing in
                    if editing {
                        model.beginInteraction()
                    } else {
                        model.endInteraction()
                    }
                },
                onReset: {
                    wheel.level = 0
                })
                .frame(width: size)
        }
    }
}
