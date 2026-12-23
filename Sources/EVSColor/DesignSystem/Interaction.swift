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

private struct RevealKey: EnvironmentKey {
    static let defaultValue: ((UUID) -> Void)? = nil
}

extension EnvironmentValues {
    /// Scrolls the scroll area around a control until the control is in view. Set by
    /// `EVSScrollArea`; nil outside one.
    var revealInScrollArea: ((UUID) -> Void)? {
        get { self[RevealKey.self] }
        set { self[RevealKey.self] = newValue }
    }
}

private struct KeyboardFocusReport: ViewModifier {
    let isFocused: Bool
    @State private var id = UUID()
    @State private var marker = AnchorBox()
    @Environment(\.revealInScrollArea) private var reveal

    func body(content: Content) -> some View {
        content
            .id(id)
            .background(AnchorReader(box: marker))
            .onChange(of: isFocused, initial: true) { _, now in
                KeyboardFocus.shared.set(id, focused: now)
                if now {
                    // When Tab lands on a control outside the visible part of a scroll
                    // area, bring it into view, then leave some room around it so its
                    // focus ring is not cut off at the edge.
                    reveal?(id)
                    marker.scrollIntoView(margin: Theme.Space.x3)
                }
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

private struct ButtonFocusKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ShownEnabledKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

private struct BehindModalKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the button a style is drawing has keyboard focus. Set by
    /// `evsButtonStyle`. SwiftUI's own `isFocused` cannot be used for this: inside a
    /// button's style it reports the focus of whatever focusable view the button sits
    /// in, not of the button.
    var buttonHasKeyboardFocus: Bool {
        get { self[ButtonFocusKey.self] }
        set { self[ButtonFocusKey.self] = newValue }
    }

    /// Whether a button should be drawn as enabled. It differs from `isEnabled` only
    /// behind an open dialog, where buttons stop working but keep their look.
    var shownEnabled: Bool? {
        get { self[ShownEnabledKey.self] }
        set { self[ShownEnabledKey.self] = newValue }
    }

    /// True for everything behind an open dialog. Controls there look the same but
    /// cannot be reached with Tab.
    var isBehindModal: Bool {
        get { self[BehindModalKey.self] }
        set { self[BehindModalKey.self] = newValue }
    }
}

/// Whether a button somewhere inside a view has keyboard focus. A list row reads it
/// to keep its buttons visible while the keyboard is on one of them.
struct ButtonFocusWithin: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct StyledButton<Style: ButtonStyle>: ViewModifier {
    let style: Style
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isBehindModal) private var behindModal

    func body(content: Content) -> some View {
        content
            .buttonStyle(style)
            .focused($focused)
            .disabled(behindModal)
            .environment(\.buttonHasKeyboardFocus, focused)
            .environment(\.shownEnabled, isEnabled)
            .preference(key: ButtonFocusWithin.self, value: focused)
            .tracksKeyboardFocus(focused)
    }
}

extension View {
    /// Applies one of the app's button styles. Use this rather than `buttonStyle`, so
    /// the style can show keyboard focus and the button stands down behind a dialog.
    func evsButtonStyle<Style: ButtonStyle>(_ style: Style) -> some View {
        modifier(StyledButton(style: style))
    }
}

/// The focus ring of a view made focusable with `.focusable()`, shown while that view
/// itself has keyboard focus and not while a button inside it does. It goes inside
/// the `.focusable()`.
struct FocusRingWhenFocused<S: InsettableShape>: View {
    let shape: S
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        if isFocused {
            FocusRing(shape: shape)
        }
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
    @Environment(\.buttonHasKeyboardFocus) private var isFocused

    var body: some View {
        configuration.label
            .overlay(alignment: style.ringAlignment) {
                if isFocused {
                    FocusRing(shape: style.ring)
                        .frame(width: style.ringSize?.width, height: style.ringSize?.height)
                }
            }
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

extension AnchorBox {
    /// Scrolls the scroll view the control sits in, if any, just far enough that the
    /// control and `margin` points around it are in view.
    func scrollIntoView(margin: CGFloat) {
        guard let view else { return }
        _ = view.scrollToVisible(view.bounds.insetBy(dx: -margin, dy: -margin))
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
