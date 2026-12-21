import EVSColorCore
import SwiftUI

/// A titled, collapsible block in the inspector.
struct InspectorSection<Content: View>: View {
    let title: String
    var onReset: (() -> Void)?
    private let content: () -> Content
    @AppStorage private var expanded: Bool

    init(_ title: String, onReset: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.onReset = onReset
        self.content = content
        _expanded = AppStorage(wrappedValue: true, "section." + title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text(title).font(.subheadline.weight(.semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if let onReset, expanded {
                    Button("Reset", action: onReset)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if expanded {
                content()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}

/// A label on the left with a control filling the rest of the row.
struct LabeledRow<Content: View>: View {
    let title: String
    private let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One adjustment: name, slider and value. Double-click the name or value to reset it.
/// A whole drag is recorded as a single undo step.
struct GradeSlider: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var defaultValue: Double = 0
    var decimals = 0

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { value = defaultValue }
            Slider(value: $value, in: range) { editing in
                if editing {
                    model.beginInteraction()
                } else {
                    model.endInteraction()
                }
            }
            .controlSize(.small)
            Text(formatted)
                .font(.caption.monospacedDigit())
                .foregroundStyle(value == defaultValue ? .secondary : .primary)
                .frame(width: 40, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { value = defaultValue }
        }
        .help("Double-click the name to reset")
    }

    private var formatted: String {
        let text = String(format: "%.\(decimals)f", value)
        // Avoid showing "-0".
        return Double(text) == 0 ? String(format: "%.\(decimals)f", 0.0) : text
    }
}

/// A colour wheel: drag the puck towards a colour to tint, double-click to centre it.
/// The slider underneath is the brightness of that tonal range.
struct ColorWheelControl: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    @Binding var wheel: ColorWheel
    @State private var dragStart: ColorWheel?

    private let size: CGFloat = 86

    private static let hueColors: [Color] = stride(from: 0.0, through: 1.0, by: 1.0 / 12.0).map {
        // SwiftUI's angles run clockwise on screen; hue runs counter-clockwise on the wheel.
        Color(hue: 1 - $0, saturation: 0.85, brightness: 0.9)
    }

    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ZStack {
                Circle().fill(AngularGradient(gradient: Gradient(colors: Self.hueColors), center: .center))
                Circle().fill(RadialGradient(
                    colors: [Color(white: 0.45), Color(white: 0.45).opacity(0)],
                    center: .center, startRadius: 0, endRadius: size / 2))
                Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 1)
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 1))
                    .offset(x: CGFloat(wheel.x) * size / 2, y: CGFloat(-wheel.y) * size / 2)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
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
            Slider(value: $wheel.level, in: -100...100) { editing in
                if editing {
                    model.beginInteraction()
                } else {
                    model.endInteraction()
                }
            }
            .controlSize(.mini)
            .frame(width: size)
            .help("Brightness of this range. Double-click the wheel to remove its tint.")
        }
    }
}
