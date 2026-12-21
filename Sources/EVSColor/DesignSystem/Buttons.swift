import SwiftUI

/// Text buttons. `primary` is the one white button on a screen; `secondary` sits on a
/// grey fill; `quiet` has no fill until hovered; `destructive` is quiet with red text.
struct EVSButtonStyle: ButtonStyle {
    enum Kind {
        case primary, secondary, quiet, destructive
    }

    enum Size {
        case small, regular, large

        var height: CGFloat {
            switch self {
            case .small: return 24
            case .regular: return 28
            case .large: return 32
            }
        }

        var padding: CGFloat {
            switch self {
            case .small: return 8
            case .regular: return 12
            case .large: return 16
            }
        }

        var font: Font {
            switch self {
            case .small: return Theme.Typography.label
            case .regular, .large: return Theme.Typography.button
            }
        }

        /// Small buttons sit inside rows and notices, four points from a rounded edge:
        /// their radius plus that gap is the radius of what holds them.
        var radius: CGFloat {
            self == .small ? Theme.Radius.inner : Theme.Radius.control
        }
    }

    var kind: Kind = .secondary
    var size: Size = .regular
    /// A slight shrink while pressed. For occasional actions (Export, dialog buttons);
    /// buttons pressed over and over stay still.
    var pressScale = false
    var fullWidth = false
    /// Keeps a button whose title changes from changing size.
    var minWidth: CGFloat?
    /// True while the menu this button opened is up: it stays filled as if held.
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        EVSButtonBody(configuration: configuration, style: self)
    }
}

private struct EVSButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: EVSButtonStyle
    @Environment(\.isEnabled) private var responds
    @Environment(\.shownEnabled) private var shownEnabled
    @Environment(\.buttonHasKeyboardFocus) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false

    /// How the button is drawn. Behind a dialog it stops responding but looks as before.
    private var isEnabled: Bool { shownEnabled ?? responds }

    var body: some View {
        let hovered = responds && (forced?.hovered ?? hovering)
        let pressed = responds && (forced?.pressed ?? configuration.isPressed)
        let focused = responds && (forced?.focused ?? isFocused)
        let shape = RoundedRectangle(cornerRadius: style.size.radius, style: .continuous)
        configuration.label
            .font(style.size.font)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, style.size.padding)
            .frame(minWidth: style.minWidth, maxWidth: style.fullWidth ? .infinity : nil)
            .frame(height: style.size.height)
            .background {
                // The white button carries the same grain as the panels.
                if style.kind == .primary && isEnabled {
                    GrainLayer(tone: .onLight).clipShape(shape)
                }
            }
            .background(shape.fill(fill(hovered: hovered, pressed: pressed || (responds && style.isOpen))))
            .overlay {
                if focused {
                    FocusRing(shape: shape)
                }
            }
            .contentShape(shape)
            .scaleEffect(style.pressScale && pressed && !reduceMotion ? 0.96 : 1)
            .animation(Theme.Motion.quick, value: pressed)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        guard isEnabled else { return Theme.Palette.textDisabled }
        switch style.kind {
        case .primary: return Theme.Palette.onActive
        case .secondary, .quiet: return Theme.Palette.textPrimary
        case .destructive: return Theme.Palette.negative
        }
    }

    private func fill(hovered: Bool, pressed: Bool) -> Color {
        switch style.kind {
        case .primary:
            guard isEnabled else { return Theme.Palette.surface }
            return pressed ? Theme.Palette.activePressed : hovered ? Theme.Palette.activeHover : Theme.Palette.active
        case .secondary:
            return pressed ? Theme.Palette.surfacePressed : hovered ? Theme.Palette.surfaceBright : Theme.Palette.surface
        case .quiet:
            return pressed ? Theme.Palette.pressed : hovered ? Theme.Palette.hover : Color.clear
        case .destructive:
            return pressed ? Theme.Palette.negative.opacity(0.28) : hovered ? Theme.Palette.negative.opacity(0.18) : Color.clear
        }
    }
}

/// A square button holding one glyph. `isOn` marks a toggle that is switched on.
struct EVSIconButtonStyle: ButtonStyle {
    var isOn = false
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        EVSIconButtonBody(configuration: configuration, style: self)
    }
}

private struct EVSIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: EVSIconButtonStyle
    @Environment(\.isEnabled) private var responds
    @Environment(\.shownEnabled) private var shownEnabled
    @Environment(\.buttonHasKeyboardFocus) private var isFocused
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false

    private var isEnabled: Bool { shownEnabled ?? responds }

    var body: some View {
        let hovered = responds && (forced?.hovered ?? hovering)
        let pressed = responds && (forced?.pressed ?? configuration.isPressed)
        let focused = responds && (forced?.focused ?? isFocused)
        let shape = RoundedRectangle(
            cornerRadius: style.size <= 24 ? Theme.Radius.inner : Theme.Radius.control, style: .continuous)
        configuration.label
            .foregroundStyle(foreground)
            .frame(width: style.size, height: style.size)
            .background(shape.fill(fill(hovered: hovered, pressed: pressed)))
            .overlay {
                if focused {
                    FocusRing(shape: shape)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        guard isEnabled else { return Theme.Palette.textDisabled }
        return style.isOn ? Theme.Palette.onActive : Theme.Palette.textSecondary
    }

    private func fill(hovered: Bool, pressed: Bool) -> Color {
        if style.isOn {
            return pressed ? Theme.Palette.activePressed : hovered ? Theme.Palette.activeHover : Theme.Palette.active
        }
        return pressed ? Theme.Palette.pressed : hovered ? Theme.Palette.hover : Color.clear
    }
}

/// An icon-only button with a name for assistive technology and a tooltip.
struct EVSIconButton: View {
    let systemName: String
    let label: String
    var isOn = false
    var size: CGFloat = 28
    var glyphSize: CGFloat = 13
    /// Nudges the glyph when its shape makes true centring look off (a play triangle).
    var glyphOffset: CGSize = .zero
    var tooltip: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: glyphSize, weight: .medium))
                .offset(glyphOffset)
        }
        .evsButtonStyle(EVSIconButtonStyle(isOn: isOn, size: size))
        .accessibilityLabel(label)
        .evsTooltip(tooltip ?? label)
    }
}

/// The trigger of a dropdown: looks like a field, shows the current choice.
struct EVSFieldButtonStyle: ButtonStyle {
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        EVSFieldButtonBody(configuration: configuration, style: self)
    }
}

private struct EVSFieldButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: EVSFieldButtonStyle
    @Environment(\.isEnabled) private var responds
    @Environment(\.shownEnabled) private var shownEnabled
    @Environment(\.buttonHasKeyboardFocus) private var isFocused
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false

    private var isEnabled: Bool { shownEnabled ?? responds }

    var body: some View {
        let hovered = responds && (forced?.hovered ?? hovering)
        let pressed = responds && (forced?.pressed ?? (configuration.isPressed || style.isOpen))
        let focused = responds && (forced?.focused ?? isFocused)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        configuration.label
            .font(Theme.Typography.body)
            .foregroundStyle(isEnabled ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
            .padding(.horizontal, Theme.Space.x2)
            .frame(height: Theme.Size.control)
            .background(shape.fill(pressed ? Theme.Palette.surfaceBright : hovered ? Theme.Palette.surfaceRaised : Theme.Palette.surface))
            .overlay {
                if focused {
                    FocusRing(shape: shape)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
