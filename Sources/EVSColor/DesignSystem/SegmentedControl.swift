import SwiftUI

/// `prominent` marks the choice with a white pill (the inspector's tabs); `subtle` uses a
/// grey pill, for options inside a panel.
enum EVSSegmentStyle {
    case prominent, subtle
}

/// A row of mutually exclusive choices.
struct EVSSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var style: EVSSegmentStyle = .subtle
    var height: CGFloat = Theme.Size.control
    /// The pill slides to the new choice. Switched off where the choice changes many
    /// times a minute and the slide would only be in the way.
    var animated = true

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let inset: CGFloat = 2

    var body: some View {
        let index = options.firstIndex { $0.value == selection }
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { offset, option in
                Segment(
                    title: option.title,
                    isSelected: offset == index,
                    style: style,
                    height: height - inset * 2
                ) {
                    selection = option.value
                }
            }
        }
        .background {
            GeometryReader { proxy in
                if let index {
                    let width = proxy.size.width / CGFloat(max(options.count, 1))
                    // The pill's radius plus the inset equals the track's radius, so the
                    // two corners stay concentric.
                    RoundedRectangle(cornerRadius: Theme.Radius.control - inset, style: .continuous)
                        .fill(pillFill)
                        .overlay {
                            if style == .prominent && isEnabled {
                                GrainLayer(tone: .onLight)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control - inset, style: .continuous))
                            }
                        }
                        .frame(width: width)
                        .offset(x: CGFloat(index) * width)
                        .animation(animated && !reduceMotion ? Theme.Motion.quick : nil, value: index)
                }
            }
        }
        .padding(inset)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.Palette.surface))
        .accessibilityElement(children: .contain)
    }

    private var pillFill: Color {
        guard isEnabled else { return Theme.Palette.surfaceRaised }
        switch style {
        case .prominent: return Theme.Palette.active
        case .subtle: return Theme.Palette.surfaceBright
        }
    }
}

private struct Segment: View {
    let title: String
    let isSelected: Bool
    let style: EVSSegmentStyle
    let height: CGFloat
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Typography.label)
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, Theme.Space.x2)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .evsButtonStyle(EVSBareButtonStyle(ring: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foreground: Color {
        guard isEnabled else { return Theme.Palette.textDisabled }
        if isSelected {
            return style == .prominent ? Theme.Palette.onActive : Theme.Palette.textPrimary
        }
        return (forced?.hovered ?? hovering) ? Theme.Palette.textPrimary : Theme.Palette.textTertiary
    }
}

/// An on/off switch with its label on the left. The whole row is the target.
struct EVSSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        EVSSwitchBody(configuration: configuration)
    }
}

private struct EVSSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false

    var body: some View {
        let hovered = isEnabled && (forced?.hovered ?? hovering)
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: Theme.Space.x2) {
                configuration.label
                    .font(Theme.Typography.body)
                    .foregroundStyle(isEnabled ? Theme.Palette.textSecondary : Theme.Palette.textDisabled)
                    .lineLimit(1)
                Spacer(minLength: Theme.Space.x2)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(track(hovered: hovered))
                    Circle()
                        .fill(knob)
                        .padding(2)
                }
                .frame(width: Self.switchSize.width, height: Self.switchSize.height)
                .animation(reduceMotion ? nil : Theme.Motion.quick, value: configuration.isOn)
            }
            .frame(height: Theme.Size.row)
            .contentShape(Rectangle())
        }
        // The whole row is the target; the focus ring goes round the switch itself.
        .evsButtonStyle(EVSBareButtonStyle(ring: Capsule(), ringSize: Self.switchSize, ringAlignment: .trailing))
        .onHover { hovering = $0 }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
        }
    }

    private static let switchSize = CGSize(width: 28, height: 16)

    private func track(hovered: Bool) -> Color {
        guard isEnabled else { return Theme.Palette.surface }
        if configuration.isOn {
            return hovered ? Theme.Palette.activeHover : Theme.Palette.active
        }
        return hovered ? Theme.Palette.surfaceBright : Theme.Palette.surfaceRaised
    }

    private var knob: Color {
        guard isEnabled else { return Theme.Palette.textDisabled }
        return configuration.isOn ? Theme.Palette.background : Theme.Palette.textTertiary
    }
}
