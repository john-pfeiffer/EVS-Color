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
            MixerSection()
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
                    // The raw profile is offered for the files the app develops itself.
                    let develops = model.selectedItem?.isDevelopable ?? false
                    return InputProfile.allCases
                        .filter { $0 != .nikonRaw || develops || input.profile == .nikonRaw }
                        .map { profile in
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
            // Always a row in this place, simply unavailable when it does not apply, so the
            // rows below never jump. A raw file has its Picture Control here: the camera's
            // own look, which a conversion LUT comes after.
            if input.profile == .nikonRaw {
                LabeledRow("Picture") {
                    EVSDropdown(title: input.pictureControl.displayName, label: "Picture Control") {
                        PictureControl.allCases.map { control in
                            EVSMenuItem.action(control.displayName, selected: control == input.pictureControl) {
                                model.change { $0.input.pictureControl = control }
                            }
                        }
                    }
                }
            } else {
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
            }
            if let camera = model.selectedItem?.memoryKey {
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

/// One colour of the picture at a time: its hue, how strong it is and how bright.
private struct MixerSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges

    var body: some View {
        let mixer = model.grade.mixer
        let band = model.mixerBand
        InspectorSection("Colour mixer", isModified: !mixer.isNeutral, onReset: {
            model.change { $0.mixer = MixerSettings() }
        }) {
            HStack(spacing: 0) {
                ForEach(MixerBand.allCases) { each in
                    MixerSwatch(band: each, isSelected: each == band, isChanged: !mixer[each].isNeutral) {
                        model.mixerBand = each
                    }
                }
            }
            // The swatches' own room would set the first and last in from the column.
            .padding(.horizontal, -Theme.Space.x2)
            GradeSlider(title: "Hue", value: model.binding(\.mixer[band].hue))
            GradeSlider(title: "Saturation", value: model.binding(\.mixer[band].saturation))
            GradeSlider(title: "Brightness", value: model.binding(\.mixer[band].brightness))
        }
    }
}

/// One of the mixer's colours. The one being changed has a ring, and a dot marks each
/// that has been changed, so the row shows at a glance what the mixer is doing.
private struct MixerSwatch: View {
    let band: MixerBand
    let isSelected: Bool
    let isChanged: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private static let size: CGFloat = 14
    /// The gap between the colour and its ring.
    private static let gap: CGFloat = 3

    /// The ring around the colour: lit on the one being changed, faint under the pointer.
    private var outline: Color {
        guard isEnabled else { return .clear }
        return isSelected ? Theme.Palette.active : hovering ? Theme.Palette.textDisabled : .clear
    }

    var body: some View {
        let ring = Self.size + Self.gap * 2
        Button(action: action) {
            VStack(spacing: 2) {
                Circle()
                    // Less saturated than the colour itself, like the colour wheels, but at
                    // full strength: dimmed, orange turns brown and yellow turns olive.
                    .fill(Color(hue: band.hue / 360, saturation: 0.72, brightness: 0.95))
                    .opacity(isEnabled ? 1 : 0.2)
                    .frame(width: Self.size, height: Self.size)
                    .frame(width: ring, height: ring)
                    .overlay(Circle().strokeBorder(outline, lineWidth: 1.5))
                Circle()
                    .fill(isChanged ? (isEnabled ? Theme.Palette.textTertiary : Theme.Palette.textDisabled) : Color.clear)
                    .frame(width: 3, height: 3)
            }
            // From the top, so that the focus ring lands on the colour's own ring.
            .frame(maxWidth: .infinity)
            .frame(height: Theme.Size.control, alignment: .top)
            .contentShape(Rectangle())
        }
        .evsButtonStyle(EVSBareButtonStyle(ring: Circle(), ringSize: CGSize(width: ring, height: ring), ringAlignment: .top))
        .onHover { hovering = $0 }
        .evsTooltip(band.displayName)
        .accessibilityLabel(band.displayName)
        .accessibilityValue(isChanged ? "Changed" : "Unchanged")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
        let isVideo = model.selectedItem?.kind != .photo
        VStack(spacing: 0) {
            EffectSection("Blur", \.blur) {
                EVSSegmentedControl(
                    selection: model.binding(\.blur.style),
                    options: BlurStyle.allCases.map { (value: $0, title: $0.displayName) })
                    .padding(.bottom, Theme.Space.x1)
                AmountSlider(\.blur)
                // Settings that do not apply to the style stay in place, unavailable.
                GradeSlider(title: "Angle", value: model.binding(\.blur.angle), range: -90...90)
                    .disabled(model.grade.blur.style.hasCenter)
                Note(model.grade.blur.style.hasCenter ? "Drag the ring on the picture to move the centre" : "Streaks along one line")
            }
            EffectSection("Echo", \.echo, unavailable: isVideo ? nil : "Video only") {
                AmountSlider(\.echo)
                GradeSlider(title: "Spacing", value: model.binding(\.echo.spacing), range: 0...100, defaultValue: EchoSettings.starting.spacing)
                GradeSlider(title: "Copies", value: model.binding(\.echo.copies), range: 1...Double(EchoSettings.maxCopies), defaultValue: EchoSettings.starting.copies)
            }
            EffectSection("Camera shake", \.shake, unavailable: isVideo ? nil : "Video only") {
                EVSSegmentedControl(
                    selection: model.binding(\.shake.style),
                    options: ShakeStyle.allCases.map { (value: $0, title: $0.displayName) })
                    .padding(.bottom, Theme.Space.x1)
                AmountSlider(\.shake)
                GradeSlider(title: "Speed", value: model.binding(\.shake.speed), range: 0...100, defaultValue: ShakeSettings.starting.speed)
                Note("Zooms in just enough to hide the edges")
            }
            SpeedSection(unavailable: isVideo ? nil : "Video only")
            EffectSection("Glow", \.glow) {
                AmountSlider(\.glow)
                GradeSlider(title: "Threshold", value: model.binding(\.glow.threshold), range: 0...100, defaultValue: 60)
                GradeSlider(title: "Radius", value: model.binding(\.glow.radius), range: 0...100, defaultValue: 50)
            }
            EffectSection("Haze", \.haze) {
                AmountSlider(\.haze)
                GradeSlider(title: "Size", value: model.binding(\.haze.size), range: 0...100, defaultValue: HazeSettings.starting.size)
            }
            EffectSection("Light leaks", \.leaks) {
                AmountSlider(\.leaks)
                GradeSlider(title: "Size", value: model.binding(\.leaks.size), range: 0...100, defaultValue: LeakSettings.starting.size)
                GradeSlider(title: "Speed", value: model.binding(\.leaks.speed), range: 0...100, defaultValue: LeakSettings.starting.speed)
                    .disabled(!isVideo)
                GradeSlider(title: "Variation", value: model.binding(\.leaks.variation), range: 1...20, defaultValue: 1)
            }
            EffectSection("Colour split", \.colorSplit) {
                EVSSegmentedControl(
                    selection: model.binding(\.colorSplit.style),
                    options: ColorSplitStyle.allCases.map { (value: $0, title: $0.displayName) })
                    .padding(.bottom, Theme.Space.x1)
                AmountSlider(\.colorSplit)
            }
            EffectSection("Glitch", \.glitch) {
                EVSSegmentedControl(
                    selection: model.binding(\.glitch.style),
                    options: GlitchStyle.allCases.map { (value: $0, title: $0.displayName) })
                    .padding(.bottom, Theme.Space.x1)
                AmountSlider(\.glitch)
                // Finer or coarser damage, with as much of the picture damaged as before.
                GradeSlider(title: "Size", value: model.binding(\.glitch.size), range: 0...100, defaultValue: GlitchSettings.starting.size)
                GradeSlider(title: "How often", value: model.binding(\.glitch.frequency), range: 0...100, defaultValue: GlitchSettings.starting.frequency)
                    .disabled(!isVideo)
                GradeSlider(title: "Variation", value: model.binding(\.glitch.variation), range: 1...20, defaultValue: 1)
                // Paused between two bursts there would seem to be nothing there.
                if isVideo {
                    Note(model.grade.glitch.style == .digital ? "Comes in bursts: play the clip to see them" : "Always worn, and worse in bursts")
                }
            }
            EffectSection("Old film", \.film) {
                GradeSlider(title: "Dust", value: model.binding(\.film.dust), range: 0...100, defaultValue: FilmSettings.starting.dust)
                GradeSlider(title: "Size", value: model.binding(\.film.size), range: 0...100, defaultValue: FilmSettings.starting.size)
                // A single picture neither flickers nor wobbles.
                GradeSlider(title: "Flicker", value: model.binding(\.film.flicker), range: 0...100, defaultValue: FilmSettings.starting.flicker)
                    .disabled(!isVideo)
                GradeSlider(title: "Wobble", value: model.binding(\.film.wobble), range: 0...100, defaultValue: FilmSettings.starting.wobble)
                    .disabled(!isVideo)
                GradeSlider(title: "Variation", value: model.binding(\.film.variation), range: 1...20, defaultValue: 1)
            }
            EffectSection("Blur vignette", \.blurVignette) {
                AmountSlider(\.blurVignette)
                GradeSlider(title: "Size", value: model.binding(\.blurVignette.size), range: 0...100, defaultValue: 50)
                GradeSlider(title: "Feather", value: model.binding(\.blurVignette.feather), range: 0...100, defaultValue: 50)
            }
            EffectSection("Vignette", \.vignette) {
                AmountSlider(\.vignette, range: -100...100)
                GradeSlider(title: "Size", value: model.binding(\.vignette.size), range: 0...100, defaultValue: 50)
                GradeSlider(title: "Feather", value: model.binding(\.vignette.feather), range: 0...100, defaultValue: 50)
            }
            EffectSection("Noise", \.noise) {
                AmountSlider(\.noise)
                GradeSlider(title: "Size", value: model.binding(\.noise.size), range: 0...100, defaultValue: NoiseSettings.starting.size)
                GradeSlider(title: "Colour", value: model.binding(\.noise.color), range: 0...100, defaultValue: NoiseSettings.starting.color)
            }
            EffectSection("Grain", \.grain) {
                AmountSlider(\.grain)
                GradeSlider(title: "Size", value: model.binding(\.grain.size), range: 0...100, defaultValue: 30)
            }
        }
        // Which rows are open belongs to the file they were opened for.
        .id(model.selectedID)
    }
}

/// One effect: a row with a switch, and its settings underneath while it is on. Switching
/// it off keeps the settings, to compare with and without.
private struct EffectSection<Effect: EffectSettings, Content: View>: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    let title: String
    let effect: WritableKeyPath<GradeSettings, Effect>
    /// Why the effect cannot be used on this file.
    let unavailable: String?
    private let content: () -> Content
    /// Dragging Amount down to nothing must not pull the slider out from under the pointer.
    @State private var staysOpen = false

    init(_ title: String, _ effect: WritableKeyPath<GradeSettings, Effect>, unavailable: String? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.effect = effect
        self.unavailable = unavailable
        self.content = content
    }

    var body: some View {
        let value = model.grade[keyPath: effect]
        let isOpen = unavailable == nil && (value.isOn || value.enabled && staysOpen)
        VStack(alignment: .leading, spacing: Theme.Space.x1) {
            Toggle(isOn: Binding(
                get: { unavailable == nil && value.isOn },
                set: { on in model.change { $0[keyPath: effect].setOn(on) } }
            )) {
                Text(title)
                    .font(Theme.Typography.labelStrong)
                    .foregroundStyle(unavailable == nil ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
            }
            .toggleStyle(EVSSwitchStyle())
            .disabled(unavailable != nil)
            .frame(height: Theme.Size.control)
            .overlay(alignment: .trailing) {
                Group {
                    if let unavailable {
                        Text(unavailable)
                            .font(Theme.Typography.small)
                            .foregroundStyle(Theme.Palette.textQuiet)
                            .padding(.trailing, Theme.Space.x2)
                    } else if isOpen {
                        Button("Reset") {
                            model.change { $0[keyPath: effect] = .starting }
                        }
                        .evsButtonStyle(EVSButtonStyle(kind: .quiet, size: .small))
                        .disabled(value == .starting)
                        .accessibilityLabel("Reset \(title)")
                    }
                }
                // Clear of the switch.
                .padding(.trailing, 28)
            }
            if isOpen {
                content()
            }
        }
        .padding(.horizontal, Theme.Space.x4)
        .padding(.top, Theme.Space.x1)
        .padding(.bottom, isOpen ? Theme.Space.x3 : Theme.Space.x1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairline(.bottom)
        .onChange(of: value.isOn, initial: true) { _, on in
            staysOpen = on || (staysOpen && model.isInteracting)
        }
    }
}

/// Slow or fast motion over a stretch of the clip. Laid out like an effect, but its
/// markers are moments of this one clip, so it is not copied with the effects.
private struct SpeedSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    /// Why it cannot be used on this file.
    let unavailable: String?

    var body: some View {
        let speed = model.grade.speed
        let isOpen = unavailable == nil && speed.enabled
        // Reset leaves the switch and the markers alone.
        let fresh = speed.cleared
        VStack(alignment: .leading, spacing: Theme.Space.x1) {
            Toggle(isOn: Binding(
                get: { isOpen },
                set: { model.setSpeedOn($0) }
            )) {
                Text("Speed ramp")
                    .font(Theme.Typography.labelStrong)
                    .foregroundStyle(unavailable == nil ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
            }
            .toggleStyle(EVSSwitchStyle())
            .disabled(unavailable != nil)
            .frame(height: Theme.Size.control)
            .overlay(alignment: .trailing) {
                Group {
                    if let unavailable {
                        Text(unavailable)
                            .font(Theme.Typography.small)
                            .foregroundStyle(Theme.Palette.textQuiet)
                            .padding(.trailing, Theme.Space.x2)
                    } else if isOpen {
                        Button("Reset") {
                            model.change { $0.speed = fresh }
                        }
                        .evsButtonStyle(EVSButtonStyle(kind: .quiet, size: .small))
                        .disabled(speed == fresh)
                        .accessibilityLabel("Reset Speed ramp")
                    }
                }
                // Clear of the switch.
                .padding(.trailing, 28)
            }
            if isOpen {
                EVSSegmentedControl(
                    selection: model.binding(\.speed.shape),
                    options: SpeedShape.allCases.map { (value: $0, title: $0.displayName) })
                    .padding(.bottom, Theme.Space.x1)
                // In stops, so that half speed is as far from the middle as double.
                GradeSlider(
                    title: "Speed", value: model.binding(\.speed.stops), range: SpeedSettings.stopsRange,
                    defaultValue: SpeedSettings().stops,
                    format: { String(format: "%.2f×", pow(2, $0)) })
                SpeedMarkerRow(title: "Start", marker: .start, time: speed.start, key: "I")
                SpeedMarkerRow(title: "End", marker: .end, time: speed.end, key: "O")
                if speed.shape == .custom {
                    GradeSlider(title: "Ramp in", value: model.binding(\.speed.rampIn), range: 0...100, defaultValue: SpeedSettings().rampIn)
                    GradeSlider(title: "Ramp out", value: model.binding(\.speed.rampOut), range: 0...100, defaultValue: SpeedSettings().rampOut)
                    GradeSlider(title: "Easing", value: model.binding(\.speed.easing), range: 0...100, defaultValue: SpeedSettings().easing)
                }
                SpeedCurve(speed: speed)
                    .frame(height: 52)
                    .padding(.top, Theme.Space.x1)
                    .accessibilityHidden(true)
                if let ramp = model.speedRamp {
                    Note("Plays for \(model.player.timecode(ramp.playedDuration)), from \(model.player.timecode(ramp.duration))")
                } else if speed.stops == 0 {
                    Note("At this speed nothing changes")
                }
                Note("Drag the markers over the timeline, or press I and O")
            }
        }
        .padding(.horizontal, Theme.Space.x4)
        .padding(.top, Theme.Space.x1)
        .padding(.bottom, isOpen ? Theme.Space.x3 : Theme.Space.x1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairline(.bottom)
    }
}

/// One end of the stretch: when it is, and a button that moves it to where the clip is now.
private struct SpeedMarkerRow: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let marker: SpeedMarker
    let time: Double
    let key: String

    var body: some View {
        LabeledRow(title) {
            HStack(spacing: Theme.Space.x2) {
                Text(model.player.timecode(time))
                    .font(Theme.Typography.value)
                    .foregroundStyle(Theme.Palette.textPrimary)
                Spacer(minLength: 0)
                Button("Set here") {
                    model.setSpeedMarker(marker)
                }
                .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                .evsTooltip("Move it to where the clip is now  \(key)")
                .accessibilityLabel("Set the \(title.lowercased()) of the speed ramp here")
            }
        }
    }
}

/// The speed over the stretch, with a little of the clip on either side: a line that
/// dips where the clip slows down and rises where it speeds up.
private struct SpeedCurve: View {
    let speed: SpeedSettings

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
        Canvas { context, size in
            // The stretch takes the middle; a seventh of the width on either side is the
            // clip before and after it.
            let lead = size.width / 7, span = size.width - lead * 2
            let mid = size.height / 2, reach = size.height / 2 - 6
            // A small change of speed is drawn larger than it is, so that its shape can
            // be read: twice as fast is more than half the way up to eight times.
            let most = abs(log2(speed.factor)), top = SpeedSettings.stopsRange.upperBound
            let scale: Double = most > 0 ? (min(most / top, 1)).squareRoot() / most : 0
            var normal = Path()
            normal.move(to: CGPoint(x: 0, y: mid))
            normal.addLine(to: CGPoint(x: size.width, y: mid))
            context.stroke(normal, with: .color(Theme.Palette.surfaceRaised), lineWidth: 1)
            for x in [lead, lead + span] {
                var edge = Path()
                edge.move(to: CGPoint(x: x, y: 4))
                edge.addLine(to: CGPoint(x: x, y: size.height - 4))
                context.stroke(edge, with: .color(Theme.Palette.surfaceRaised), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: mid))
            line.addLine(to: CGPoint(x: lead, y: mid))
            let steps = 96
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let stops: Double = log2(speed.factor) * speed.weight(t)
                let up = reach * CGFloat(stops * scale)
                line.addLine(to: CGPoint(x: lead + span * CGFloat(t), y: mid - up))
            }
            line.addLine(to: CGPoint(x: lead + span, y: mid))
            line.addLine(to: CGPoint(x: size.width, y: mid))
            // Filled towards the normal speed, which shows at a glance whether it is
            // slower or faster.
            context.fill(line, with: .color(Theme.Palette.textSecondary.opacity(0.14)))
            context.stroke(line, with: .color(Theme.Palette.textSecondary), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .background(shape.fill(Theme.Palette.raised))
        .clipShape(shape)
    }
}

/// How strong an effect is.
private struct AmountSlider<Effect: EffectSettings>: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    let effect: WritableKeyPath<GradeSettings, Effect>
    let range: ClosedRange<Double>

    init(_ effect: WritableKeyPath<GradeSettings, Effect>, range: ClosedRange<Double> = 0...100) {
        self.effect = effect
        self.range = range
    }

    var body: some View {
        GradeSlider(
            title: "Amount", value: model.binding(effect.appending(path: \.amount)), range: range,
            defaultValue: Effect.starting.amount)
    }
}

/// A line of small print under a group of controls.
private struct Note: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Theme.Typography.small)
            .foregroundStyle(Theme.Palette.textQuiet)
            .lineLimit(1)
            .padding(.top, Theme.Space.x1)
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
