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
