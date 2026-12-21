import EVSColorCore
import SwiftUI

/// Every part of the design system in every state. Open it with the launch argument
/// `-gallery 1` (2 and 3 are the other pages). The "Rest" samples are live, so hover,
/// press and keyboard focus can be tried on them; the others are held in their state.
struct GalleryView: View {
    @State var page: Int
    @State private var isFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                Group {
                    switch page {
                    case 2: GalleryControls()
                    case 3: GalleryOverlays()
                    default: GalleryBasics()
                    }
                }
                .padding(Theme.Space.x6)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background(Theme.Palette.background)
        .overlay(PopupLayer(center: PopupCenter.shared))
        .background(WindowChrome(barHeight: Theme.Size.topBar, isFullScreen: $isFullScreen))
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 600)
        .focusEffectDisabled()
    }

    private var topBar: some View {
        HStack(spacing: Theme.Space.x3) {
            Text("Components")
                .font(Theme.Typography.title)
                .foregroundStyle(Theme.Palette.textPrimary)
            EVSSegmentedControl(
                selection: $page,
                options: [(value: 1, title: "Basics"), (value: 2, title: "Controls"), (value: 3, title: "Overlays")])
                .frame(width: 264)
            Spacer(minLength: Theme.Space.x4)
            EVSIconButton(systemName: "circle.lefthalf.filled", label: "Show original", tooltip: "Show original  \\") {}
            MenuAnchor(alignTrailing: true, minWidth: 200, items: { GalleryOverlays.menuItems }) { open in
                Button(action: open) {
                    HStack(spacing: 6) {
                        Text("Presets")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.Palette.textQuiet)
                    }
                }
                .buttonStyle(EVSButtonStyle(kind: .quiet))
            }
            Button("Export") {}
                .buttonStyle(EVSButtonStyle(kind: .primary, pressScale: true))
        }
        .padding(.leading, isFullScreen ? Theme.Space.x4 : WindowChrome.buttonsWidth)
        .padding(.trailing, Theme.Space.x3)
        .frame(height: Theme.Size.topBar)
        .background(WindowDragArea())
        .hairline(.bottom)
    }
}

private struct GallerySection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            Text(title.uppercased())
                .font(Theme.Typography.smallStrong)
                .kerning(0.6)
                .foregroundStyle(Theme.Palette.textQuiet)
            content()
        }
    }
}

/// A sample held in one state, with the state's name under it.
private struct Sample<Content: View>: View {
    let label: String
    var forced: ForcedInteraction?
    var disabled = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
                .environment(\.forcedInteraction, forced)
                .disabled(disabled)
            Text(label)
                .font(Theme.Typography.small)
                .foregroundStyle(Theme.Palette.textQuiet)
        }
    }
}

private struct StateSpec {
    let name: String
    let forced: ForcedInteraction?
    let disabled: Bool

    static let all = [
        StateSpec(name: "Rest (live)", forced: nil, disabled: false),
        StateSpec(name: "Hover", forced: ForcedInteraction(hovered: true), disabled: false),
        StateSpec(name: "Pressed", forced: ForcedInteraction(hovered: true, pressed: true), disabled: false),
        StateSpec(name: "Focused", forced: ForcedInteraction(focused: true), disabled: false),
        StateSpec(name: "Disabled", forced: nil, disabled: true),
    ]
}

// MARK: - Page 1

private struct GalleryBasics: View {
    private static let kinds: [(name: String, kind: EVSButtonStyle.Kind)] = [
        (name: "Primary", kind: .primary),
        (name: "Secondary", kind: .secondary),
        (name: "Quiet", kind: .quiet),
        (name: "Destructive", kind: .destructive),
    ]

    private let columnWidth: CGFloat = 124

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x6) {
            GallerySection(title: "Surfaces and text") {
                HStack(alignment: .top, spacing: Theme.Space.x3) {
                    Swatch(name: "Canvas", hex: "0B0B0B", color: Theme.Palette.canvas)
                    Swatch(name: "Background", hex: "161616", color: Theme.Palette.background)
                    Swatch(name: "Raised", hex: "1F1F1F", color: Theme.Palette.raised)
                    Swatch(name: "Surface", hex: "292929", color: Theme.Palette.surface)
                    Swatch(name: "Surface 2", hex: "383838", color: Theme.Palette.surfaceRaised)
                    Swatch(name: "Surface 3", hex: "484848", color: Theme.Palette.surfaceBright)
                    Swatch(name: "Text", hex: "DEDEDE", color: Theme.Palette.textPrimary)
                    Swatch(name: "Text 2", hex: "C4C4C4", color: Theme.Palette.textSecondary)
                    Swatch(name: "Text 3", hex: "ABABAB", color: Theme.Palette.textTertiary)
                }
                HStack(alignment: .top, spacing: Theme.Space.x3) {
                    Swatch(name: "Quiet", hex: "8C8C8C", color: Theme.Palette.textQuiet)
                    Swatch(name: "Disabled", hex: "5D5D5D", color: Theme.Palette.textDisabled)
                    Swatch(name: "Negative", hex: "DE5B5D", color: Theme.Palette.negative)
                }
            }
            GallerySection(title: "Type") {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x6) {
                    Text("Heading 20").font(Theme.Typography.heading)
                    Text("Title 14").font(Theme.Typography.title)
                    Text("Button 13").font(Theme.Typography.button)
                    Text("Label 12").font(Theme.Typography.label)
                    Text("Body 12").font(Theme.Typography.body)
                    Text("Small 11").font(Theme.Typography.small)
                    Text("-1.25   00:01:22:14").font(Theme.Typography.value)
                }
                .foregroundStyle(Theme.Palette.textPrimary)
            }
            GallerySection(title: "Buttons") {
                VStack(alignment: .leading, spacing: Theme.Space.x3) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 96, height: 1)
                        ForEach(StateSpec.all, id: \.name) { state in
                            Text(state.name)
                                .font(Theme.Typography.small)
                                .foregroundStyle(Theme.Palette.textQuiet)
                                .frame(width: columnWidth, alignment: .leading)
                        }
                    }
                    ForEach(Self.kinds, id: \.name) { entry in
                        HStack(spacing: 0) {
                            Text(entry.name)
                                .font(Theme.Typography.body)
                                .foregroundStyle(Theme.Palette.textSecondary)
                                .frame(width: 96, alignment: .leading)
                            ForEach(StateSpec.all, id: \.name) { state in
                                Button(entry.name) {}
                                    .buttonStyle(EVSButtonStyle(kind: entry.kind, pressScale: true))
                                    .environment(\.forcedInteraction, state.forced)
                                    .disabled(state.disabled)
                                    .frame(width: columnWidth, alignment: .leading)
                            }
                        }
                    }
                    HStack(spacing: Theme.Space.x3) {
                        Text("Sizes")
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.Palette.textSecondary)
                            .frame(width: 84, alignment: .leading)
                        Button("Small 24") {}.buttonStyle(EVSButtonStyle(size: .small))
                        Button("Regular 28") {}.buttonStyle(EVSButtonStyle(size: .regular))
                        Button("Large 32") {}.buttonStyle(EVSButtonStyle(size: .large))
                        Button("A name far too long for its button") {}
                            .buttonStyle(EVSButtonStyle())
                            .frame(width: 150)
                    }
                }
            }
            HStack(alignment: .top, spacing: Theme.Space.x8) {
                GallerySection(title: "Icon buttons") {
                    HStack(alignment: .top, spacing: Theme.Space.x4) {
                        ForEach(StateSpec.all, id: \.name) { state in
                            Sample(label: state.name, forced: state.forced, disabled: state.disabled) {
                                EVSIconButton(systemName: "backward.frame.fill", label: "Previous frame") {}
                            }
                        }
                        Sample(label: "On", forced: ForcedInteraction()) {
                            EVSIconButton(systemName: "circle.lefthalf.filled", label: "Original", isOn: true) {}
                        }
                        Sample(label: "On, hover", forced: ForcedInteraction(hovered: true)) {
                            EVSIconButton(systemName: "circle.lefthalf.filled", label: "Original", isOn: true) {}
                        }
                    }
                }
                GallerySection(title: "Dropdown field") {
                    HStack(alignment: .top, spacing: Theme.Space.x3) {
                        Sample(label: "Rest (live)") {
                            EVSDropdown(title: "F-Log", items: { GalleryOverlays.profileItems })
                                .frame(width: 120)
                        }
                        Sample(label: "Hover", forced: ForcedInteraction(hovered: true)) {
                            EVSDropdown(title: "F-Log2", items: { [] }).frame(width: 96)
                        }
                        Sample(label: "Long name", forced: ForcedInteraction()) {
                            EVSDropdown(title: "XT4_FLog_FGamut_to_WDR_BT.709_33grid_V.1.01", items: { [] }).frame(width: 150)
                        }
                        Sample(label: "Disabled", disabled: true) {
                            EVSDropdown(title: "F-Gamut", items: { [] }).frame(width: 96)
                        }
                    }
                }
            }
        }
    }
}

private struct Swatch: View {
    let name: String
    let hex: String
    let color: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            shape
                .fill(color)
                .frame(width: 84, height: 36)
                .overlay(shape.strokeBorder(Theme.Palette.ring, lineWidth: 1))
            Text(name)
                .font(Theme.Typography.small)
                .foregroundStyle(Theme.Palette.textSecondary)
            Text(hex)
                .font(Theme.Typography.smallValue)
                .foregroundStyle(Theme.Palette.textQuiet)
        }
    }
}

// MARK: - Page 2

private struct GalleryControls: View {
    @State private var tab = 0
    @State private var shape = 0
    @State private var codec = 1
    @State private var switchA = false
    @State private var switchB = true
    @State private var wheelA = ColorWheel()
    @State private var wheelB = ColorWheel(x: 0.35, y: 0.25, level: 20)

    private let rowWidth: CGFloat = 308

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.x8) {
            VStack(alignment: .leading, spacing: Theme.Space.x6) {
                GallerySection(title: "Sliders") {
                    VStack(alignment: .leading, spacing: Theme.Space.x1) {
                        SliderSample(title: "Exposure", value: 1.25, range: -5...5, decimals: 2, note: "Live: drag, Shift-drag, double-click")
                        SliderSample(title: "Contrast", value: -40, note: "Below neutral")
                        SliderSample(title: "Highlights", value: 0, note: "At neutral")
                        SliderSample(title: "Amount", value: 45, range: 0...100, origin: nil, note: "One-way")
                        SliderSample(title: "Shadows", value: 30, forced: ForcedInteraction(hovered: true), note: "Hover")
                        SliderSample(title: "Whites", value: 60, forced: ForcedInteraction(hovered: true, pressed: true), note: "Dragging")
                        SliderSample(title: "Intensity", value: 100, range: 0...100, origin: nil, disabled: true, note: "Disabled")
                        SliderSample(title: "Temperature", value: -100, note: "At the end")
                    }
                }
                GallerySection(title: "Switches") {
                    VStack(alignment: .leading, spacing: Theme.Space.x1) {
                        Toggle("Invert (live)", isOn: $switchA)
                        Toggle("Limit to a brightness range (live)", isOn: $switchB)
                        Toggle("Off, hover", isOn: .constant(false))
                            .environment(\.forcedInteraction, ForcedInteraction(hovered: true))
                        Toggle("On, hover", isOn: .constant(true))
                            .environment(\.forcedInteraction, ForcedInteraction(hovered: true))
                        Toggle("Disabled", isOn: .constant(true))
                            .disabled(true)
                    }
                    .toggleStyle(EVSSwitchStyle())
                    .frame(width: rowWidth)
                }
            }
            VStack(alignment: .leading, spacing: Theme.Space.x6) {
                GallerySection(title: "Segmented control") {
                    VStack(alignment: .leading, spacing: Theme.Space.x3) {
                        Sample(label: "Prominent: the inspector's tabs (live)") {
                            EVSSegmentedControl(
                                selection: $tab,
                                options: [(value: 0, title: "Grade"), (value: 1, title: "Effects"), (value: 2, title: "Masks")],
                                style: .prominent)
                                .frame(width: rowWidth)
                        }
                        Sample(label: "Subtle: options inside a panel (live)") {
                            EVSSegmentedControl(
                                selection: $shape,
                                options: [(value: 0, title: "Radial"), (value: 1, title: "Linear"), (value: 2, title: "Luminance")])
                                .frame(width: rowWidth)
                        }
                        Sample(label: "Two options") {
                            EVSSegmentedControl(
                                selection: $codec,
                                options: [(value: 0, title: "H.264"), (value: 1, title: "HEVC 10-bit")])
                                .frame(width: rowWidth)
                        }
                        Sample(label: "Disabled", disabled: true) {
                            EVSSegmentedControl(
                                selection: .constant(0),
                                options: [(value: 0, title: ".mov"), (value: 1, title: ".mp4")])
                                .frame(width: rowWidth)
                        }
                    }
                }
                GallerySection(title: "Progress") {
                    HStack(spacing: Theme.Space.x4) {
                        EVSProgressBar(fraction: 0.43)
                            .frame(width: 200)
                        Text("43%")
                            .font(Theme.Typography.value)
                            .foregroundStyle(Theme.Palette.textTertiary)
                        EVSSpinner()
                    }
                }
                GallerySection(title: "Text field") {
                    TextFieldSample()
                }
                GallerySection(title: "Colour wheel") {
                    HStack(alignment: .top, spacing: Theme.Space.x6) {
                        ColorWheelControl(title: "Live", wheel: $wheelA)
                        ColorWheelControl(title: "Tinted", wheel: $wheelB)
                        ColorWheelControl(title: "Disabled", wheel: .constant(ColorWheel()))
                            .disabled(true)
                    }
                }
            }
        }
    }
}

private struct TextFieldSample: View {
    @State private var text = "Warm evening"

    var body: some View {
        EVSTextField(placeholder: "Preset name", text: $text)
            .frame(width: 308)
    }
}

private struct SliderSample: View {
    let title: String
    @State var value: Double
    var range: ClosedRange<Double> = -100...100
    var origin: Double? = 0
    var decimals = 0
    var forced: ForcedInteraction?
    var disabled = false
    var note = ""

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            Text(title)
                .font(Theme.Typography.body)
                .foregroundStyle(disabled ? Theme.Palette.textDisabled : Theme.Palette.textSecondary)
                .frame(width: Theme.Size.rowLabel, alignment: .leading)
            EVSSlider(value: $value, range: range, origin: origin, accessibilityLabel: title, onReset: {
                value = origin ?? range.lowerBound
            })
            .environment(\.forcedInteraction, forced)
            .frame(width: 168)
            Text(String(format: "%.\(decimals)f", value))
                .font(Theme.Typography.value)
                .foregroundStyle(disabled ? Theme.Palette.textDisabled : Theme.Palette.textPrimary)
                .frame(width: Theme.Size.rowValue, alignment: .trailing)
            Text(note)
                .font(Theme.Typography.small)
                .foregroundStyle(Theme.Palette.textQuiet)
                .padding(.leading, Theme.Space.x2)
        }
        .frame(height: Theme.Size.row)
        .disabled(disabled)
    }
}

// MARK: - Page 3

struct GalleryOverlays: View {
    @State private var quality = 1

    static var profileItems: [EVSMenuItem] {
        [
            .action("Standard (Rec.709)") {},
            .action("F-Log", selected: true) {},
            .action("F-Log2") {},
            .action("GP-Log") {},
        ]
    }

    static var menuItems: [EVSMenuItem] {
        [
            .caption("Saved looks"),
            EVSMenuItem(title: "Teal shadows", trailingIcon: "trash", trailingLabel: "Delete preset", trailingAction: {}),
            EVSMenuItem(title: "Warm evening", trailingIcon: "trash", trailingLabel: "Delete preset", trailingAction: {}),
            EVSMenuItem(title: "A preset with a very long name that will not fit", trailingIcon: "trash",
                        trailingLabel: "Delete preset", trailingAction: {}),
            .separator,
            .action("Save current as preset…") {},
            .action("Unavailable", enabled: false) {},
            .action("Delete all", destructive: true) {},
        ]
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.x8) {
            VStack(alignment: .leading, spacing: Theme.Space.x6) {
                GallerySection(title: "Menu") {
                    HStack(alignment: .top, spacing: Theme.Space.x4) {
                        Sample(label: "Second row highlighted") {
                            EVSMenuPanel(items: Self.menuItems, width: 240, highlighted: 2)
                        }
                        Sample(label: "With a tick") {
                            EVSMenuPanel(items: Self.profileItems, width: 180, highlighted: nil)
                        }
                    }
                }
                GallerySection(title: "Tooltip") {
                    HStack(spacing: Theme.Space.x4) {
                        EVSTipLabel(text: "Previous frame  ←")
                        EVSTipLabel(text: "Show original  \\")
                    }
                }
                GallerySection(title: "Toast") {
                    ToastContainer {
                        HStack(spacing: Theme.Space.x3) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Export finished")
                                    .font(Theme.Typography.label)
                                    .foregroundStyle(Theme.Palette.textPrimary)
                                Text("DSCF0412 graded.mov")
                                    .font(Theme.Typography.small)
                                    .foregroundStyle(Theme.Palette.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: Theme.Space.x2)
                            Button("Show in Finder") {}
                                .buttonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                            EVSIconButton(systemName: "xmark", label: "Dismiss", size: 24, glyphSize: 10) {}
                        }
                        .padding(.leading, Theme.Space.x3)
                        .padding(.trailing, Theme.Space.x2)
                        .padding(.vertical, Theme.Space.x2)
                        .frame(width: 340)
                    }
                }
            }
            GallerySection(title: "Dialog") {
                DialogContainer(width: 400) {
                    VStack(alignment: .leading, spacing: Theme.Space.x4) {
                        DialogHeader(title: "Export", subtitle: "DSCF0412.MOV")
                        VStack(alignment: .leading, spacing: Theme.Space.x2) {
                            Text("Quality")
                                .font(Theme.Typography.label)
                                .foregroundStyle(Theme.Palette.textTertiary)
                            EVSSegmentedControl(
                                selection: $quality,
                                options: [(value: 0, title: "Smaller"), (value: 1, title: "High"), (value: 2, title: "Best")])
                        }
                        Text("The picture is written upright in Rec.709, with the original audio.")
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.Palette.textQuiet)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: Theme.Space.x2) {
                            Spacer()
                            Button("Cancel") {}
                                .buttonStyle(EVSButtonStyle(kind: .secondary, size: .large, pressScale: true))
                            Button("Export…") {}
                                .buttonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true))
                        }
                    }
                }
                .frame(width: 480, height: 320)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            }
        }
    }
}
