import EVSColorCore
import SwiftUI

/// The column of controls on the right: the histogram, then one of three pages.
struct InspectorView: View {
    @EnvironmentObject private var model: AppModel

    static let width = Theme.Size.inspectorWidth

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: Theme.Space.x3) {
                HistogramView(model: model.viewer.histogram)
                // Switching pages happens all the time while grading, so it is instant.
                EVSSegmentedControl(
                    selection: $model.inspectorTab,
                    options: InspectorTab.allCases.map { (value: $0, title: $0.title) },
                    style: .prominent,
                    animated: false)
            }
            // The same inset as everything below, so the column has one left edge.
            .padding(Theme.Space.x4)
            // The top of the column is part of the window's top edge: it drags the window.
            .background(WindowDragArea())
            .hairline(.bottom)

            EVSScrollArea {
                Group {
                    switch model.inspectorTab {
                    case .grade: GradePage()
                    case .effects: EffectsPage()
                    case .masks: MasksPage()
                    }
                }
                .frame(width: Self.width, alignment: .leading)
            }
            // Each page starts at its top.
            .id(model.inspectorTab)
            .disabled(model.selectedItem == nil)
        }
        .frame(width: Self.width)
        .panelBackground()
    }
}

// MARK: - Grade

private struct GradePage: View {
    var body: some View {
        VStack(spacing: 0) {
            InputSection()
            LensSection()
            LightSection()
            ColorSection()
            WheelsSection()
            LookSection()
        }
    }
}

/// A dropdown of the LUT library, with a first entry for "no LUT" and the import commands.
private struct LUTDropdown: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    let label: String
    let noneTitle: String
    let selection: String?
    let onSelect: (String?) -> Void

    var body: some View {
        EVSDropdown(title: title, label: label) {
            var items: [EVSMenuItem] = [
                .action(noneTitle, selected: selection == nil) { onSelect(nil) },
            ]
            if !model.lutNames.isEmpty {
                items.append(.separator)
                for name in model.lutNames {
                    items.append(.action(name, selected: name == selection) { onSelect(name) })
                }
            }
            items.append(.separator)
            items.append(.action("Import LUT…") {
                if let name = model.importLUTPanel().first {
                    onSelect(name)
                }
            })
            items.append(.action("Show LUT Folder") {
                model.revealLUTFolder()
            })
            return items
        }
    }

    private var title: String {
        guard let selection else { return noneTitle }
        return model.lutNames.contains(selection) ? selection : "\(selection) (missing)"
    }
}

private struct InputSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let input = model.grade.input
        InspectorSection("Input") {
            LabeledRow("Profile") {
                EVSDropdown(title: input.profile.displayName, label: "Profile") {
                    InputProfile.allCases.map { profile in
                        EVSMenuItem.action(profile.displayName, selected: profile == input.profile) {
                            model.change { $0.input.profile = profile }
                        }
                    }
                }
            }
            LabeledRow("Conversion") {
                LUTDropdown(
                    label: "Conversion",
                    noneTitle: input.profile.isLog ? "Built-in" : "None",
                    selection: input.conversion == .lut ? input.conversionLUT : nil
                ) { name in
                    model.change { grade in
                        if let name {
                            grade.input.conversion = .lut
                            grade.input.conversionLUT = name
                        } else {
                            grade.input.conversion = .builtIn
                        }
                    }
                }
            }
            // Always in place, and simply unavailable when it does not apply, so the
            // rows below never jump.
            LabeledRow("Gamut") {
                EVSDropdown(title: input.gamut.displayName, label: "Gamut") {
                    InputGamut.allCases.map { gamut in
                        EVSMenuItem.action(gamut.displayName, selected: gamut == input.gamut) {
                            model.change { $0.input.gamut = gamut }
                        }
                    }
                }
            }
            .disabled(!(input.profile.isLog && input.conversion == .builtIn))
            if let camera = model.selectedItem?.camera {
                Text("Remembered for \(camera)")
                    .font(Theme.Typography.small)
                    .foregroundStyle(Theme.Palette.textQuiet)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, Theme.Space.x1)
            }
        }
    }
}

private struct LensSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let lens = model.grade.lens
        let start = model.selectedItem?.defaultLens ?? LensSettings()
        let usual = LensSettings(mode: lens.mode)
        InspectorSection("Lens", isModified: lens != start, onReset: {
            model.change { $0.lens = start }
        }) {
            LabeledRow("Straighten") {
                EVSDropdown(title: lens.mode.displayName, label: "Straighten") {
                    LensMode.allCases.map { mode in
                        EVSMenuItem.action(mode.displayName, selected: mode == lens.mode) {
                            // Each lens has its own framing to start from. Choosing the
                            // one already in use changes nothing.
                            if mode != model.grade.lens.mode {
                                model.change { $0.lens = LensSettings(mode: mode) }
                            }
                        }
                    }
                }
            }
            Group {
                GradeSlider(title: "Amount", value: model.binding(\.lens.amount), range: 0...100, defaultValue: usual.amount)
                GradeSlider(title: "Zoom", value: model.binding(\.lens.zoom), range: 0...100, defaultValue: usual.zoom)
            }
            .disabled(lens.mode == .off)
            if let recorded = model.selectedItem?.recordedLens {
                Text(recorded == .linear ? "Shot in Linear, already straight" : "Shot in \(recorded.displayName)")
                    .font(Theme.Typography.small)
                    .foregroundStyle(Theme.Palette.textQuiet)
                    .lineLimit(1)
                    .padding(.top, Theme.Space.x1)
            }
        }
    }
}

private struct LightSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let basic = model.grade.basic
        let fresh = BasicSettings()
        let modified = basic.exposure != fresh.exposure || basic.contrast != fresh.contrast
            || basic.highlights != fresh.highlights || basic.shadows != fresh.shadows
            || basic.whites != fresh.whites || basic.blacks != fresh.blacks
        InspectorSection("Light", isModified: modified, onReset: {
            model.change { grade in
                grade.basic.exposure = fresh.exposure
                grade.basic.contrast = fresh.contrast
                grade.basic.highlights = fresh.highlights
                grade.basic.shadows = fresh.shadows
                grade.basic.whites = fresh.whites
                grade.basic.blacks = fresh.blacks
            }
        }) {
            GradeSlider(title: "Exposure", value: model.binding(\.basic.exposure), range: -5...5, decimals: 2)
            GradeSlider(title: "Contrast", value: model.binding(\.basic.contrast))
            GradeSlider(title: "Highlights", value: model.binding(\.basic.highlights))
            GradeSlider(title: "Shadows", value: model.binding(\.basic.shadows))
            GradeSlider(title: "Whites", value: model.binding(\.basic.whites))
            GradeSlider(title: "Blacks", value: model.binding(\.basic.blacks))
        }
    }
}

private struct ColorSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let basic = model.grade.basic
        let modified = basic.temperature != 0 || basic.tint != 0 || basic.saturation != 0 || basic.vibrance != 0
        InspectorSection("Colour", isModified: modified, onReset: {
            model.change { grade in
                grade.basic.temperature = 0
                grade.basic.tint = 0
                grade.basic.saturation = 0
                grade.basic.vibrance = 0
            }
        }) {
            GradeSlider(title: "Temperature", value: model.binding(\.basic.temperature))
            GradeSlider(title: "Tint", value: model.binding(\.basic.tint))
            GradeSlider(title: "Saturation", value: model.binding(\.basic.saturation))
            GradeSlider(title: "Vibrance", value: model.binding(\.basic.vibrance))
        }
    }
}

private struct WheelsSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        InspectorSection("Colour wheels", isModified: model.grade.wheels != WheelSettings(), onReset: {
            model.change { $0.wheels = WheelSettings() }
        }) {
            HStack(alignment: .top, spacing: 0) {
                ColorWheelControl(title: "Shadows", wheel: model.binding(\.wheels.shadows))
                Spacer(minLength: Theme.Space.x1)
                ColorWheelControl(title: "Midtones", wheel: model.binding(\.wheels.midtones))
                Spacer(minLength: Theme.Space.x1)
                ColorWheelControl(title: "Highlights", wheel: model.binding(\.wheels.highlights))
            }
            .padding(.top, Theme.Space.x1)
        }
    }
}

private struct LookSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        InspectorSection("Look", isModified: model.grade.look != LookSettings(), onReset: {
            model.change { $0.look = LookSettings() }
        }) {
            LabeledRow("LUT") {
                LUTDropdown(label: "Look LUT", noneTitle: "None", selection: model.grade.look.lut) { name in
                    model.change { $0.look.lut = name }
                }
            }
            GradeSlider(title: "Intensity", value: model.binding(\.look.intensity), range: 0...100, defaultValue: 100)
                .disabled(model.grade.look.lut == nil)
        }
    }
}

// MARK: - Effects

private struct EffectsPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let grade = model.grade
        VStack(spacing: 0) {
            InspectorSection("Glow", isModified: grade.glow != GlowSettings(), onReset: {
                model.change { $0.glow = GlowSettings() }
            }) {
                GradeSlider(title: "Amount", value: model.binding(\.glow.amount), range: 0...100)
                GradeSlider(title: "Threshold", value: model.binding(\.glow.threshold), range: 0...100, defaultValue: 60)
                GradeSlider(title: "Radius", value: model.binding(\.glow.radius), range: 0...100, defaultValue: 50)
            }
            InspectorSection("Blur vignette", isModified: grade.blurVignette != BlurVignetteSettings(), onReset: {
                model.change { $0.blurVignette = BlurVignetteSettings() }
            }) {
                GradeSlider(title: "Amount", value: model.binding(\.blurVignette.amount), range: 0...100)
                GradeSlider(title: "Size", value: model.binding(\.blurVignette.size), range: 0...100, defaultValue: 50)
                GradeSlider(title: "Feather", value: model.binding(\.blurVignette.feather), range: 0...100, defaultValue: 50)
            }
            InspectorSection("Vignette", isModified: grade.vignette != VignetteSettings(), onReset: {
                model.change { $0.vignette = VignetteSettings() }
            }) {
                GradeSlider(title: "Amount", value: model.binding(\.vignette.amount))
                GradeSlider(title: "Size", value: model.binding(\.vignette.size), range: 0...100, defaultValue: 50)
                GradeSlider(title: "Feather", value: model.binding(\.vignette.feather), range: 0...100, defaultValue: 50)
            }
            InspectorSection("Grain", isModified: grade.grain != GrainSettings(), onReset: {
                model.change { $0.grain = GrainSettings() }
            }) {
                GradeSlider(title: "Amount", value: model.binding(\.grain.amount), range: 0...100)
                GradeSlider(title: "Size", value: model.binding(\.grain.size), range: 0...100, defaultValue: 30)
            }
        }
    }
}

// MARK: - Masks

private struct MasksPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let masks = model.grade.masks
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                HStack(spacing: Theme.Space.x2) {
                    Text("Masks")
                        .font(Theme.Typography.labelStrong)
                        .foregroundStyle(Theme.Palette.textPrimary)
                    Text("\(masks.count) of \(GradeSettings.maxMasks)")
                        .font(Theme.Typography.smallValue)
                        .foregroundStyle(Theme.Palette.textQuiet)
                    Spacer(minLength: 0)
                    MenuAnchor(alignTrailing: true, minWidth: 180, items: { addItems }) { open, isOpen in
                        Button(action: open) {
                            HStack(spacing: Theme.Space.x1) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Add")
                            }
                        }
                        .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .small, pressScale: true, isOpen: isOpen))
                    }
                    .disabled(masks.count >= GradeSettings.maxMasks)
                }
                .frame(height: Theme.Size.control)

                if masks.isEmpty {
                    Text("A mask limits an adjustment to part of the picture: a face, the sky, or only the highlights.")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.textQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: Theme.Space.x1) {
                        ForEach(masks) { mask in
                            MaskRow(mask: mask, isSelected: mask.id == model.selectedMaskID)
                        }
                    }
                    // The rows' rounded ends reach a little past the text column, so
                    // their labels line up with everything else in the panel.
                    .padding(.horizontal, -Theme.Space.x2)
                    Toggle("Show the selected mask's area in red", isOn: $model.showMaskOverlay)
                        .toggleStyle(EVSSwitchStyle())
                }
            }
            .padding(.horizontal, Theme.Space.x4)
            .padding(.top, Theme.Space.x2)
            .padding(.bottom, Theme.Space.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hairline(.bottom)

            if let mask = model.selectedMask {
                MaskEditor(mask: mask)
            } else if !masks.isEmpty {
                Text("Select a mask to change it.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.textQuiet)
                    .padding(Theme.Space.x4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var addItems: [EVSMenuItem] {
        [
            .action("Radial") { model.addMask(.radial) },
            .action("Linear gradient") { model.addMask(.linear) },
            .action("Brightness range") { model.addMask(.none) },
        ]
    }
}

private struct MaskRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    let mask: MaskLayer
    let isSelected: Bool
    @Environment(\.isBehindModal) private var behindModal
    @State private var hovering = false
    @FocusState private var rowFocused: Bool
    @State private var buttonFocused = false

    var body: some View {
        // The row's buttons keep their place and only fade in, so nothing moves. They
        // also show while the keyboard is on the row, so focus never lands on a button
        // that cannot be seen.
        let showsActions = hovering || isSelected || rowFocused || buttonFocused
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.surface, style: .continuous)
        let buttonFocus = $buttonFocused
        HStack(spacing: Theme.Space.x1) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(mask.enabled ? Theme.Palette.textTertiary : Theme.Palette.textDisabled)
                .frame(width: Theme.Space.x4)
            Text(mask.name)
                .font(Theme.Typography.body)
                .foregroundStyle(mask.enabled ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, Theme.Space.x1)
            Spacer(minLength: Theme.Space.x1)
            EVSIconButton(
                systemName: mask.enabled ? "eye" : "eye.slash",
                label: mask.enabled ? "Switch off \(mask.name)" : "Switch on \(mask.name)",
                size: 24, glyphSize: 11,
                tooltip: mask.enabled ? "Switch this mask off" : "Switch this mask on"
            ) {
                model.updateMask(mask.id) { $0.enabled.toggle() }
            }
            // A mask that is switched off always shows it.
            .opacity(showsActions || !mask.enabled ? 1 : 0)
            EVSIconButton(
                systemName: "trash", label: "Delete \(mask.name)", size: 24, glyphSize: 11,
                tooltip: "Delete this mask"
            ) {
                model.removeMask(mask.id)
            }
            .opacity(showsActions ? 1 : 0)
        }
        .padding(.leading, Theme.Space.x2)
        .padding(.trailing, Theme.Space.x1)
        .frame(height: 32)
        // The buttons' radius plus the four points around them equals the row's radius.
        .background(shape.fill(isSelected ? Theme.Palette.surface : hovering ? Theme.Palette.hover : Color.clear))
        .overlay(FocusRingWhenFocused(shape: shape))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggleSelection)
        .onHover { hovering = $0 }
        .onPreferenceChange(ButtonFocusWithin.self) { buttonFocus.wrappedValue = $0 }
        .focusable(!behindModal, interactions: .activate)
        .focused($rowFocused)
        .onKeyPress(keys: [.space, .return]) { _ in
            toggleSelection()
            return .handled
        }
        .tracksKeyboardFocus(rowFocused)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mask.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func toggleSelection() {
        model.selectedMaskID = isSelected ? nil : mask.id
    }

    private var icon: String {
        switch mask.shape {
        case .radial: return "circle.dashed"
        case .linear: return "square.split.1x2"
        case .none: return "sun.max"
        }
    }
}

private struct MaskEditor: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    let mask: MaskLayer

    var body: some View {
        let id = mask.id
        let adjusted = mask.exposure != 0 || mask.contrast != 0 || mask.saturation != 0
            || mask.temperature != 0 || mask.tint != 0 || mask.strength != 100
        VStack(spacing: 0) {
            InspectorSection("Area") {
                EVSSegmentedControl(
                    selection: model.maskBinding(id, \.shape, fallback: .radial),
                    options: [
                        (value: MaskShape.radial, title: "Radial"),
                        (value: MaskShape.linear, title: "Linear"),
                        (value: MaskShape.none, title: "Whole frame"),
                    ])
                    .padding(.bottom, Theme.Space.x1)
                // Settings that do not apply to the shape stay in place, unavailable.
                GradeSlider(title: "Feather", value: model.maskBinding(id, \.feather, fallback: 50), range: 0...100, defaultValue: 50)
                    .disabled(mask.shape != .radial)
                Toggle("Invert", isOn: model.maskBinding(id, \.invert, fallback: false))
                    .toggleStyle(EVSSwitchStyle())
                    .disabled(mask.shape == .none)
            }
            InspectorSection("Brightness range") {
                Toggle("Only where this bright", isOn: model.maskBinding(id, \.lumaEnabled, fallback: false))
                    .toggleStyle(EVSSwitchStyle())
                Group {
                    GradeSlider(title: "From", value: model.maskBinding(id, \.lumaLow, fallback: 0), range: 0...100)
                    GradeSlider(title: "To", value: model.maskBinding(id, \.lumaHigh, fallback: 100), range: 0...100, defaultValue: 100)
                    GradeSlider(title: "Softness", value: model.maskBinding(id, \.lumaSoftness, fallback: 10), range: 0...50, defaultValue: 10)
                }
                .disabled(!mask.lumaEnabled)
            }
            InspectorSection("Adjustment", isModified: adjusted, onReset: {
                model.updateMask(id) { mask in
                    mask.exposure = 0
                    mask.contrast = 0
                    mask.saturation = 0
                    mask.temperature = 0
                    mask.tint = 0
                    mask.strength = 100
                }
            }) {
                GradeSlider(title: "Exposure", value: model.maskBinding(id, \.exposure, fallback: 0), range: -4...4, decimals: 2)
                GradeSlider(title: "Contrast", value: model.maskBinding(id, \.contrast, fallback: 0))
                GradeSlider(title: "Saturation", value: model.maskBinding(id, \.saturation, fallback: 0))
                GradeSlider(title: "Temperature", value: model.maskBinding(id, \.temperature, fallback: 0))
                GradeSlider(title: "Tint", value: model.maskBinding(id, \.tint, fallback: 0))
                GradeSlider(title: "Strength", value: model.maskBinding(id, \.strength, fallback: 100), range: 0...100, defaultValue: 100)
            }
        }
    }
}
