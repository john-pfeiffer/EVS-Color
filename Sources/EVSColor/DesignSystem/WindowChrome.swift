import AppKit
import SwiftUI
import os

private let chromeLog = Logger(subsystem: "com.evs.color", category: "window")

/// Sets the window up for the app's own top bar: no title bar, content up to the top
/// edge, and the close/minimise/zoom buttons centred in the bar's height.
struct WindowChrome: NSViewRepresentable {
    let barHeight: CGFloat
    /// Where the top bar's own content can start: a gap past the window buttons, whose
    /// size differs between macOS versions, or the normal inset in full screen, where
    /// there are none.
    @Binding var leadingInset: CGFloat
    /// Told as soon as the window starts to enter or leave full screen.
    var onFullScreen: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(barHeight: barHeight, leadingInset: $leadingInset, onFullScreen: onFullScreen)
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
        private let onFullScreen: (Bool) -> Void
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var watched: [ObjectIdentifier] = []
        private var isLayingOut = false
        private var correctionsThisTurn = 0

        init(barHeight: CGFloat, leadingInset: Binding<CGFloat>, onFullScreen: @escaping (Bool) -> Void) {
            self.barHeight = barHeight
            self.leadingInset = leadingInset
            self.onFullScreen = onFullScreen
        }

        func attach(to window: NSWindow?) {
            guard let window, window !== self.window else { return }
            self.window = window
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = false
            window.backgroundColor = NSColor(srgbRed: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0, alpha: 1)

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
                        _ = self?.layout()
                    }
                }
                observers.append(observer)
            }
            // The layout changes as the transition starts, so the window arrives in
            // full screen, or back from it, already arranged.
            let transitions: [(Notification.Name, Bool)] = [
                (NSWindow.willEnterFullScreenNotification, true),
                (NSWindow.didEnterFullScreenNotification, true),
                (NSWindow.willExitFullScreenNotification, false),
                (NSWindow.didExitFullScreenNotification, false),
            ]
            for (name, fullScreen) in transitions {
                let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.onFullScreen(fullScreen)
                    }
                }
                observers.append(observer)
            }
            if window.styleMask.contains(.fullScreen) {
                DispatchQueue.main.async { [weak self] in
                    self?.onFullScreen(true)
                }
            }
            chromeLog.debug("window chrome attached")
            let reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            chromeLog.debug("reduce motion is \(reducesMotion ? "on" : "off", privacy: .public)")
            layout()
            DispatchQueue.main.async { [weak self] in
                self?.layout()
            }
        }

        /// The notifications above do not cover every time AppKit lays the title bar out:
        /// it can also happen a moment after one of them, which left the buttons at the
        /// system's height until the next. Watching the frames themselves catches each
        /// one in the layout pass that made it, before anything is drawn.
        private func watch(_ view: NSView) {
            let id = ObjectIdentifier(view)
            guard !watched.contains(id) else { return }
            watched.append(id)
            view.postsFrameChangedNotifications = true
            let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated {
                    self?.frameMoved()
                }
            }
            observers.append(observer)
        }

        private func frameMoved() {
            guard !isLayingOut else { return }
            // Should AppKit ever answer a correction with another layout, give way for
            // the rest of this turn rather than go round in circles.
            guard correctionsThisTurn < 8 else { return }
            guard layout() else { return }
            if correctionsThisTurn == 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.correctionsThisTurn = 0
                }
            }
            correctionsThisTurn += 1
            chromeLog.debug("window buttons put back")
        }

        /// Returns whether anything had to move.
        @discardableResult
        private func layout() -> Bool {
            guard let window else { return false }
            isLayingOut = true
            defer { isLayingOut = false }
            guard !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let minimise = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let container = close.superview?.superview else {
                publish(inset: Theme.Space.x4)
                return false
            }
            var moved = false
            // Make the strip that holds the buttons as tall as the top bar, then centre
            // the buttons in it.
            var frame = container.frame
            frame.size.height = barHeight
            frame.origin.y = window.frame.height - barHeight
            if container.frame != frame {
                container.frame = frame
                moved = true
            }
            let spacing = minimise.frame.minX - close.frame.minX
            for (index, button) in [close, minimise, zoom].enumerated() {
                let origin = NSPoint(
                    x: WindowChrome.buttonsLeading + CGFloat(index) * spacing,
                    y: ((barHeight - button.frame.height) / 2).rounded())
                if button.frame.origin != origin {
                    button.setFrameOrigin(origin)
                    moved = true
                }
            }
            let buttonsEnd = WindowChrome.buttonsLeading + 2 * spacing + zoom.frame.width
            publish(inset: (buttonsEnd + Theme.Space.x3).rounded())
            watch(container)
            for button in [close, minimise, zoom] {
                watch(button)
            }
            return moved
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
