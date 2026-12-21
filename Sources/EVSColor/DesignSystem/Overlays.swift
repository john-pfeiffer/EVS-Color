import SwiftUI

/// A dialog in the middle of the window, over a dimmed backdrop. It arrives with a
/// slight scale (0.98 to 1) and leaves with a short fade.
struct DialogContainer<Content: View>: View {
    var width: CGFloat = 420
    /// Called when the backdrop is clicked. Leave nil for a dialog that needs an answer.
    var onDismiss: (() -> Void)?
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        ZStack {
            Theme.Palette.scrim
                .opacity(shown ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss?()
                }
            content()
                .padding(Theme.Space.x5)
                .frame(width: width, alignment: .leading)
                .raisedSurface(radius: Theme.Radius.dialog, fill: Theme.Palette.background)
                .scaleEffect(shown || reduceMotion ? 1 : 0.98)
                .opacity(shown ? 1 : 0)
        }
        .onAppear {
            withAnimation(Theme.Motion.easeOut(0.2)) {
                shown = true
            }
        }
    }
}

/// The heading of a dialog: a bold title and an optional line under it.
struct DialogHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x1) {
            Text(title)
                .font(Theme.Typography.heading)
                .foregroundStyle(Theme.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

/// A short message that floats above the content. It slides up a fixed twelve points
/// as it appears, whatever its size.
struct ToastContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        content()
            .raisedSurface(radius: Theme.Radius.panel)
            .offset(y: shown || reduceMotion ? 0 : 12)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(Theme.Motion.enter) {
                    shown = true
                }
            }
    }
}

/// A thin progress bar that shows exactly the fraction it is given.
struct EVSProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.surfaceRaised)
                Capsule()
                    .fill(Theme.Palette.active)
                    .frame(width: max(proxy.size.height, proxy.size.width * CGFloat(min(max(fraction, 0), 1))))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// A small ring that turns while something loads. With Reduce Motion it stays still.
struct EVSSpinner: View {
    var size: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(Theme.Palette.textTertiary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    turning = true
                }
            }
            .accessibilityLabel("Loading")
    }
}

/// A single-line text field in the app's style.
struct EVSTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(Theme.Typography.button)
            .foregroundStyle(Theme.Palette.textPrimary)
            .tint(Theme.Palette.active)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(shape.fill(Theme.Palette.surface))
            .overlay(shape.strokeBorder(focused ? Theme.Palette.active : Color.clear, lineWidth: 1.5))
            .focused($focused)
            .onSubmit(onSubmit)
            .onAppear {
                focused = true
            }
    }
}

/// Holds its content back for a moment, then fades it in. For a loading mark, so
/// something that loads at once never flashes one.
struct AppearsAfterDelay: ViewModifier {
    var delay = 0.3
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(Theme.Motion.quick.delay(delay)) {
                    shown = true
                }
            }
    }
}
