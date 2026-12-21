import SwiftUI

/// Follows how far a scroll area has been scrolled, for its position marker.
@MainActor
final class ScrollTracker: ObservableObject {
    @Published private(set) var offset: CGFloat = 0
    @Published private(set) var contentLength: CGFloat = 0
    @Published private(set) var isVisible = false
    private var hideTask: Task<Void, Never>?

    func update(offset: CGFloat, contentLength: CGFloat) {
        let moved = abs(offset - self.offset) > 0.5
        if moved || abs(contentLength - self.contentLength) > 0.5 {
            self.offset = offset
            self.contentLength = contentLength
        }
        if moved {
            flash()
        }
    }

    /// Shows the marker, then lets it fade once scrolling has stopped.
    func flash() {
        if !isVisible {
            isVisible = true
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.isVisible = false
        }
    }
}

/// A scroll view without the system scroll bar. While the content is longer than the
/// view, a thin marker shows the position during scrolling and fades afterwards. A
/// control that takes keyboard focus outside the visible part is scrolled into view.
struct EVSScrollArea<Content: View>: View {
    var axis: Axis = .vertical
    @ViewBuilder let content: () -> Content

    // Held as plain state, not observed here: only the marker redraws while scrolling.
    @State private var tracker = ScrollTracker()
    @State private var space = UUID()

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(axis == .vertical ? .vertical : .horizontal) {
                content()
                    .background(
                        GeometryReader { proxy in
                            let frame = proxy.frame(in: .named(space))
                            Color.clear
                                .onChange(of: frame, initial: true) { _, frame in
                                    tracker.update(
                                        offset: axis == .vertical ? -frame.minY : -frame.minX,
                                        contentLength: axis == .vertical ? frame.height : frame.width)
                                }
                        }
                    )
            }
            // `.never`, not `.hidden`: with a mouse attached macOS otherwise keeps its
            // own scroll bar, which also takes its width out of the content.
            .scrollIndicators(.never)
            .environment(\.revealInScrollArea, { (id: UUID) in
                reader.scrollTo(id)
            })
        }
        .coordinateSpace(name: space)
        // Tab order follows where controls are on screen. Treating the area as one
        // group keeps that order tied to the area's own frame, not to how far its
        // content has been scrolled.
        .focusSection()
        .overlay(ScrollMarker(tracker: tracker, axis: axis))
        .onAppear {
            // A brief showing on arrival says there is more to scroll to.
            tracker.flash()
        }
    }
}

private struct ScrollMarker: View {
    @ObservedObject var tracker: ScrollTracker
    let axis: Axis

    var body: some View {
        GeometryReader { proxy in
            let viewport = axis == .vertical ? proxy.size.height : proxy.size.width
            let content = tracker.contentLength
            if viewport > 0, content > viewport + 1 {
                let length = max(24, viewport * viewport / content)
                // Four points thick, two in from the edge and from both ends.
                let travel = max(viewport - length - 4, 0)
                let progress = min(max(tracker.offset / (content - viewport), 0), 1)
                let position = 2 + travel * progress
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: axis == .vertical ? 4 : length, height: axis == .vertical ? length : 4)
                    .offset(
                        x: axis == .vertical ? proxy.size.width - 6 : position,
                        y: axis == .vertical ? position : proxy.size.height - 6)
                    .opacity(tracker.isVisible ? 1 : 0)
                    .animation(.easeOut(duration: tracker.isVisible ? 0.1 : 0.4), value: tracker.isVisible)
            }
        }
        .allowsHitTesting(false)
    }
}
