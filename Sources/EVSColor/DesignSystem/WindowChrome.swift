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
    /// Called during that transition each time the window has been laid out afresh,
    /// for anything that draws itself and must be redrawn there and then. It is given
    /// the size the window is heading for, when that is known.
    var onArranged: (CGSize?) -> Void = { _ in }
    /// Called when the transition has ended.
    var onSettled: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(
            barHeight: barHeight, leadingInset: $leadingInset,
            onFullScreen: onFullScreen, onArranged: onArranged, onSettled: onSettled)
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
        private let onArranged: (CGSize?) -> Void
        private let onSettled: () -> Void
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var watched: [ObjectIdentifier] = []
        private var isLayingOut = false
        private var correctionsThisTurn = 0
        private var windowedInset = WindowChrome.defaultInset
        private var isInTransition = false
        private var transition = 0
        /// The window's size before it went into full screen, to come back to.
        private var windowedSize: CGSize?
        /// The size the window is on its way to during a transition.
        private var destination: CGSize?

        init(
            barHeight: CGFloat, leadingInset: Binding<CGFloat>,
            onFullScreen: @escaping (Bool) -> Void, onArranged: @escaping (CGSize?) -> Void,
            onSettled: @escaping () -> Void
        ) {
            self.barHeight = barHeight
            self.leadingInset = leadingInset
            self.onFullScreen = onFullScreen
            self.onArranged = onArranged
            self.onSettled = onSettled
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
            let resized = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated {
                    guard let self, self.isInTransition else { return }
                    self.arrangeNow()
                }
            }
            observers.append(resized)
            // The layout changes as the transition starts, so the window arrives in
            // full screen, or back from it, already arranged.
            let transitions: [(Notification.Name, Bool, Bool)] = [
                (NSWindow.willEnterFullScreenNotification, true, true),
                (NSWindow.didEnterFullScreenNotification, true, false),
                (NSWindow.willExitFullScreenNotification, false, true),
                (NSWindow.didExitFullScreenNotification, false, false),
            ]
            for (name, fullScreen, isStart) in transitions {
                let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        self?.fullScreenChanged(to: fullScreen, isStart: isStart)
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

        private func fullScreenChanged(to fullScreen: Bool, isStart: Bool) {
            guard isStart else {
                onFullScreen(fullScreen)
                settle()
                return
            }
            if fullScreen, let window {
                windowedSize = window.frame.size
                // A full-screen window stops short of a camera housing in the display.
                destination = window.screen.map { screen in
                    let insets = screen.safeAreaInsets
                    return CGSize(
                        width: screen.frame.width - insets.left - insets.right,
                        height: screen.frame.height - insets.top - insets.bottom)
                }
            } else {
                destination = windowedSize
            }
            onFullScreen(fullScreen)
            isInTransition = true
            transition += 1
            // Should the transition never report its end, stop waiting for it.
            let started = transition
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isInTransition, self.transition == started else { return }
                    self.settle()
                }
            }
            // In full screen there are no window buttons for the top bar to clear.
            leadingInset.wrappedValue = fullScreen ? Theme.Space.x4 : windowedInset
            arrangeNow()
            chromeLog.debug("full screen \(fullScreen ? "entering" : "leaving", privacy: .public)")
        }

        private func settle() {
            guard isInTransition else { return }
            isInTransition = false
            destination = nil
            onSettled()
        }

        /// macOS takes its pictures of the window for the transition straight after the
        /// notification, and again once it has resized the window. Each time the new
        /// arrangement has to be drawn already, not on the next turn of the run loop.
        private func arrangeNow() {
            guard let window else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            onArranged(destination)
            window.displayIfNeeded()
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
            windowedInset = (buttonsEnd + Theme.Space.x3).rounded()
            publish(inset: windowedInset)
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
