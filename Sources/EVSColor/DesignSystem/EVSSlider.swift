import AppKit
import SwiftUI

/// The app's slider: a thin track, a white handle, and a fill that grows from `origin`.
/// A slider that goes both ways passes its neutral value as the origin, so the fill
/// shows how far, and in which direction, the setting is from neutral.
///
/// Dragging responds immediately with no animation. Clicking the track jumps there;
/// dragging the handle moves it from where it is. Holding Shift moves it a fifth as far
/// for fine adjustments. With keyboard focus, the arrow keys move it a step and
/// Shift-arrow ten steps.
struct EVSSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var origin: Double?
    var compact = false
    var accessibilityLabel = ""
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onReset: (() -> Void)?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isBehindModal) private var behindModal
    @Environment(\.forcedInteraction) private var forced
    @State private var hovering = false
    @State private var anchor: DragAnchor?
    @FocusState private var keyboardFocused: Bool

    private struct DragAnchor {
        var value: Double
        var x: CGFloat
        var fine: Bool
    }

    private var handleSize: CGFloat { compact ? 10 : 12 }
    private var haloSize: CGFloat { handleSize + 8 }
    private let trackHeight: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            let usable = max(proxy.size.width - handleSize, 1)
            let x = handleSize / 2 + usable * fraction(of: value)
            let originX = handleSize / 2 + usable * fraction(of: origin ?? range.lowerBound)
            let dragging = forced?.pressed ?? (anchor != nil)
            let hovered = isEnabled && (forced?.hovered ?? hovering)
            let ink = isEnabled ? Theme.Palette.active : Theme.Palette.textDisabled
            let focused = isEnabled && (forced?.focused ?? keyboardFocused)
            let ringSize = handleSize + 8

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.Palette.surfaceRaised)
                    .frame(height: trackHeight)
                    .padding(.horizontal, handleSize / 2 - 1)
                if origin != nil {
                    // A tick at the neutral point.
                    Capsule()
                        .fill(Theme.Palette.surfaceBright)
                        .frame(width: 2, height: 6)
                        .offset(x: originX - 1)
                }
                Capsule()
                    .fill(ink)
                    .frame(width: abs(x - originX), height: trackHeight)
                    .offset(x: min(x, originX))
                Circle()
                    .fill(Color.white.opacity(dragging ? 0.18 : hovered ? 0.10 : 0))
                    .frame(width: haloSize, height: haloSize)
                    .offset(x: x - haloSize / 2)
                Circle()
                    .fill(ink)
                    .frame(width: handleSize, height: handleSize)
                    .shadow(color: Color.black.opacity(0.45), radius: 1.5, x: 0, y: 1)
                    .offset(x: x - handleSize / 2)
                if focused {
                    Circle()
                        .strokeBorder(Theme.Palette.active, lineWidth: 1.5)
                        .frame(width: ringSize, height: ringSize)
                        .offset(x: x - ringSize / 2)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(drag(usable: usable, handleX: x))
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onReset?()
            })
        }
        .frame(height: 20)
        .onHover { hovering = $0 }
        .focusable(isEnabled && !behindModal, interactions: .activate)
        .focused($keyboardFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow]) { press in
            let direction: Double = press.key == .leftArrow || press.key == .downArrow ? -1 : 1
            nudge(by: direction * (press.modifiers.contains(.shift) ? 10 : 1))
            return .handled
        }
        .tracksKeyboardFocus(keyboardFocused)
        .accessibilityRepresentation {
            Slider(value: $value, in: range) {
                Text(accessibilityLabel)
            }
        }
    }

    private func fraction(of v: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((v - range.lowerBound) / span, 0), 1))
    }

    private func clamped(_ v: Double) -> Double {
        min(max(v, range.lowerBound), range.upperBound)
    }

    /// One keyboard step: a whole unit on a wide range, finer on a narrow one. Each
    /// press is its own edit, so it can be undone on its own.
    private func nudge(by steps: Double) {
        let span = range.upperBound - range.lowerBound
        let step = span >= 20 ? 1.0 : span >= 2 ? 0.05 : 0.01
        let next = clamped(((value + steps * step) / step).rounded() * step)
        guard next != value else { return }
        onEditingChanged(true)
        value = next
        onEditingChanged(false)
    }

    private func drag(usable: CGFloat, handleX: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { gesture in
                let span = range.upperBound - range.lowerBound
                let fine = NSEvent.modifierFlags.contains(.shift)
                var current = anchor
                if current == nil {
                    onEditingChanged(true)
                    var start = value
                    // A press away from the handle jumps to that point; a press on the
                    // handle picks it up where it is.
                    if abs(gesture.startLocation.x - handleX) > handleSize / 2 + 3 {
                        start = clamped(range.lowerBound + Double((gesture.startLocation.x - handleSize / 2) / usable) * span)
                    }
                    current = DragAnchor(value: start, x: gesture.startLocation.x, fine: fine)
                } else if current?.fine != fine {
                    // Shift went down or up mid-drag: carry on from here at the new speed.
                    current = DragAnchor(value: value, x: gesture.location.x, fine: fine)
                }
                guard let active = current else { return }
                anchor = active
                let travel = Double((gesture.location.x - active.x) / usable) * span * (fine ? 0.2 : 1)
                let next = clamped(active.value + travel)
                if next != value {
                    value = next
                }
            }
            .onEnded { _ in
                anchor = nil
                onEditingChanged(false)
            }
    }
}
