import SwiftUI

/// A dialog in the middle of the window, over a dimmed backdrop. It arrives with a
/// slight scale (0.98 to 1) and leaves with a short fade. Its content sits well inside
/// its edge, so its corners follow nothing but the shared surface radius.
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
                .padding(Theme.Space.x6)
                .frame(width: width, alignment: .leading)
                .raisedSurface(fill: Theme.Palette.background)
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

/// The surface of a notice that floats above the content. It slides up a fixed twelve
/// points as it appears, whatever its size.
struct ToastContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        content()
            .raisedSurface()
            .offset(y: shown || reduceMotion ? 0 : 12)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(Theme.Motion.enter) {
                    shown = true
                }
            }
    }
}

/// Sizes shared by the notices shown over the viewer.
enum EVSNotice {
    static let width: CGFloat = 360
    /// A small button with four points above and below it.
    static let rowHeight: CGFloat = 32
}

/// A one-line notice: a message, at most one action, and a close button. The buttons
/// sit four points inside the notice on every side, so their corners and its corners
/// are concentric.
struct EVSToast: View {
    let message: String
    var actionTitle: String?
    var onAction: () -> Void = {}
    var onDismiss: () -> Void = {}

    var body: some View {
        ToastContainer {
            HStack(spacing: Theme.Space.x1) {
                Text(message)
                    .font(Theme.Typography.label)
                    .foregroundStyle(Theme.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Theme.Space.x2)
                if let actionTitle {
                    Button(actionTitle, action: onAction)
                        .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                }
                EVSIconButton(systemName: "xmark", label: "Dismiss", size: 24, glyphSize: 10, action: onDismiss)
            }
            .padding(.leading, Theme.Space.x3)
            .padding(.trailing, Theme.Space.x1)
            .frame(width: EVSNotice.width, height: EVSNotice.rowHeight)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A notice for something under way: what it is, how far along, and a way to stop it.
struct EVSProgressNotice: View {
    let message: String
    let fraction: Double
    var onCancel: () -> Void = {}

    var body: some View {
        ToastContainer {
            VStack(spacing: Theme.Space.x1) {
                HStack(spacing: Theme.Space.x2) {
                    Text(message)
                        .font(Theme.Typography.label)
                        .foregroundStyle(Theme.Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    // Wide enough for "100%", so the button beside it never moves.
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(Theme.Typography.value)
                        .foregroundStyle(Theme.Palette.textTertiary)
                        .frame(width: 36, alignment: .trailing)
                    Button("Cancel", action: onCancel)
                        .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                }
                .padding(.leading, Theme.Space.x3)
                .padding(.trailing, Theme.Space.x1)
                .frame(height: EVSNotice.rowHeight)
                EVSProgressBar(fraction: fraction)
                    .padding(.horizontal, Theme.Space.x3)
                    .padding(.bottom, Theme.Space.x3)
            }
            .frame(width: EVSNotice.width)
        }
        .accessibilityElement(children: .contain)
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
            .padding(.horizontal, Theme.Space.x3)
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
