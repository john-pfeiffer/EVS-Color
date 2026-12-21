import AppKit
import SwiftUI

/// Sets the window up for the app's own top bar: no title bar, content up to the top
/// edge, and the close/minimise/zoom buttons centred in the bar's height.
struct WindowChrome: NSViewRepresentable {
    let barHeight: CGFloat
    /// Where the top bar's own content can start: a gap past the window buttons, whose
    /// size differs between macOS versions, or the normal inset in full screen, where
    /// there are none.
    @Binding var leadingInset: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(barHeight: barHeight, leadingInset: $leadingInset)
    }

    func makeNSView(context: Context) -> NSView {
        let view = ChromeProbeView()
        let coordinator = context.coordinator
        view.onWindow = { window in
            coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor
    final class Coordinator {
        private let barHeight: CGFloat
        private let leadingInset: Binding<CGFloat>
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(barHeight: CGFloat, leadingInset: Binding<CGFloat>) {
            self.barHeight = barHeight
            self.leadingInset = leadingInset
        }

        func attach(to window: NSWindow?) {
            guard let window, window !== self.window else { return }
            self.window = window
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = false
            window.backgroundColor = NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x16 / 255.0, alpha: 1)

            // AppKit puts the buttons back whenever it lays the title bar out again.
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            for name in names {
                let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.layout()
                    }
                }
                observers.append(observer)
            }
            layout()
            DispatchQueue.main.async { [weak self] in
                self?.layout()
            }
        }

        private func layout() {
            guard let window else { return }
            guard !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let minimise = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let container = close.superview?.superview else {
                publish(inset: Theme.Space.x4)
                return
            }
            // Make the strip that holds the buttons as tall as the top bar, then centre
            // the buttons in it.
            var frame = container.frame
            frame.size.height = barHeight
            frame.origin.y = window.frame.height - barHeight
            container.frame = frame
            let spacing = minimise.frame.minX - close.frame.minX
            for (index, button) in [close, minimise, zoom].enumerated() {
                button.setFrameOrigin(NSPoint(
                    x: WindowChrome.buttonsLeading + CGFloat(index) * spacing,
                    y: ((barHeight - button.frame.height) / 2).rounded()))
            }
            let buttonsEnd = WindowChrome.buttonsLeading + 2 * spacing + zoom.frame.width
            publish(inset: (buttonsEnd + Theme.Space.x3).rounded())
        }

        private func publish(inset: CGFloat) {
            guard abs(leadingInset.wrappedValue - inset) > 0.5 else { return }
            let binding = leadingInset
            DispatchQueue.main.async {
                binding.wrappedValue = inset
            }
        }
    }

    /// Where the first window button starts: as far from the window's left edge as the
    /// buttons are from its top.
    static let buttonsLeading: CGFloat = 16
    /// The inset used until the buttons have been measured.
    static let defaultInset: CGFloat = 88
}

private final class ChromeProbeView: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// An empty stretch of the top bar: drag it to move the window, double-click it for the
/// system's title-bar action.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DragView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.miniaturize(nil)
            case "None": break
            default: window.zoom(nil)
            }
        } else {
            window.performDrag(with: event)
        }
    }
}
