import AppKit
import SwiftUI

/// Lets the component gallery show a control as hovered, pressed or focused without
/// a pointer being there. Real use leaves it nil.
struct ForcedInteraction: Equatable {
    var hovered = false
    var pressed = false
    var focused = false
}

private struct ForcedInteractionKey: EnvironmentKey {
    static let defaultValue: ForcedInteraction? = nil
}

extension EnvironmentValues {
    var forcedInteraction: ForcedInteraction? {
        get { self[ForcedInteractionKey.self] }
        set { self[ForcedInteractionKey.self] = newValue }
    }
}

/// The white ring shown around a control that has keyboard focus.
struct FocusRing<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape
            .inset(by: -2)
            .stroke(Theme.Palette.active, lineWidth: 1.5)
            .allowsHitTesting(false)
    }
}

/// Whether one of the app's own controls has keyboard focus. That only happens with
/// "Keyboard navigation" switched on in System Settings. The viewer's single-key
/// shortcuts stand down while it does, so Space presses the focused button and the
/// arrow keys move the focused slider instead of playing or stepping the clip.
final class KeyboardFocus {
    static let shared = KeyboardFocus()
    private var focused: Set<UUID> = []

    var isOnControl: Bool { !focused.isEmpty }

    func set(_ id: UUID, focused isFocused: Bool) {
        if isFocused {
            focused.insert(id)
        } else {
            focused.remove(id)
        }
    }
}

private struct KeyboardFocusReport: ViewModifier {
    let isFocused: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused, initial: true) { _, now in
                KeyboardFocus.shared.set(id, focused: now)
            }
            .onDisappear {
                KeyboardFocus.shared.set(id, focused: false)
            }
    }
}

extension View {
    /// Tells `KeyboardFocus` when this control gains or loses keyboard focus.
    func tracksKeyboardFocus(_ isFocused: Bool) -> some View {
        modifier(KeyboardFocusReport(isFocused: isFocused))
    }
}

/// A button with no look of its own that still shows keyboard focus, as a ring in the
/// given shape. For controls that draw themselves: a segment, a switch, a list row.
struct EVSBareButtonStyle<Ring: InsettableShape>: ButtonStyle {
    let ring: Ring
    /// The size of the ring when it is smaller than the button, and where it sits.
    var ringSize: CGSize?
    var ringAlignment: Alignment = .center

    func makeBody(configuration: Configuration) -> some View {
        EVSBareButtonBody(configuration: configuration, style: self)
    }
}

private struct EVSBareButtonBody<Ring: InsettableShape>: View {
    let configuration: ButtonStyleConfiguration
    let style: EVSBareButtonStyle<Ring>
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .overlay(alignment: style.ringAlignment) {
                if isEnabled && isFocused {
                    FocusRing(shape: style.ring)
                        .frame(width: style.ringSize?.width, height: style.ringSize?.height)
                }
            }
            .tracksKeyboardFocus(isEnabled && isFocused)
    }
}

/// Remembers where a control sits in its window, so a menu or tooltip can be placed
/// beside it. The frame is read only when asked for, not on every layout pass.
final class AnchorBox {
    fileprivate(set) weak var view: NSView?

    /// The control's frame in its window, measured from the top-left as SwiftUI does.
    var frame: CGRect {
        guard let view, let content = view.window?.contentView else { return .zero }
        let rect = view.convert(view.bounds, to: nil)
        return CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }
}

private final class AnchorNSView: NSView {
    // Purely a position marker: clicks go to whatever it sits behind.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct AnchorReader: NSViewRepresentable {
    let box: AnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = AnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}
