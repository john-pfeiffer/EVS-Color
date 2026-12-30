import EVSColorCore
import EVSColorD3D
import Foundation

/// Where the next row of a column of controls goes.
struct Column {
    var x: Float
    var w: Float
    var y: Float

    /// A row of the usual height, and the gap after it.
    mutating func row(_ height: Float = Theme.control) -> Box {
        let box = Box(x: x, y: y, w: w, h: height)
        y += height + Theme.x1
        return box
    }
}

extension App {
    // MARK: The column on the right

    func drawInspector(_ box: Box) {
        window.fill(box, Theme.background)
        window.fill(Box(x: box.x, y: box.y, w: 1, h: box.h), Theme.hairline)
        let inner = Box(x: box.x + Theme.x4, y: box.y + Theme.x4, w: box.w - Theme.x4 * 2, h: 72)
        drawHistogram(inner)
        let tabs = Box(x: inner.x, y: inner.maxY + Theme.x3, w: inner.w, h: Theme.control)
        if let chosen = ui.segmented("tab", ["Grade", "Effects", "Masks"], selected: inspectorTab, tabs) {
            inspectorTab = chosen
            // Each page starts at its top.
            ui.resetScroll("inspector")
        }
        let top = tabs.maxY + Theme.x4
        window.fill(Box(x: box.x, y: top - 1, w: box.w, h: 1), Theme.hairline)
        let page = Box(x: box.x + 1, y: top, w: box.w - 1, h: max(box.maxY - top, 1))
        let enabled = model.selectedItem != nil
        switch inspectorTab {
        case 0:
            let offset = ui.beginScroll("inspector", page, content: gradeHeight)
            var column = Column(x: page.x + Theme.x4, w: page.w - Theme.x4 * 2, y: page.y - offset)
            inputSection(&column, enabled: enabled)
            lensSection(&column, enabled: enabled)
            lightSection(&column, enabled: enabled)
            colourSection(&column, enabled: enabled)
            mixerSection(&column, enabled: enabled)
            wheelsSection(&column, enabled: enabled)
            lookSection(&column, enabled: enabled)
            gradeHeight = column.y + offset - page.y
            ui.endScroll()
        case 1:
            let offset = ui.beginScroll("inspector", page, content: effectsHeight)
            var column = Column(x: page.x + Theme.x4, w: page.w - Theme.x4 * 2, y: page.y - offset)
            effectsPage(&column, enabled: enabled)
            effectsHeight = column.y + offset - page.y
            ui.endScroll()
        default:
            let offset = ui.beginScroll("inspector", page, content: masksHeight)
            var column = Column(x: page.x + Theme.x4, w: page.w - Theme.x4 * 2, y: page.y - offset)
            masksPage(&column, enabled: enabled)
            masksHeight = column.y + offset - page.y
            ui.endScroll()
        }
    }

    /// Red, green and blue of the graded picture, shadows on the left.
    private func drawHistogram(_ box: Box) {
        window.fill(box, radius: Theme.radiusControl, Theme.canvas)
        window.pushClip(box.inset(1, 1))
        // Quarter marks, so a level can be read off at a glance.
        for quarter in 1...3 {
            let x = (box.x + box.w * Float(quarter) / 4).rounded() + 0.5
            window.line(x, box.y, x, box.maxY, width: 1, 0xFFFFFF0F)
        }
        if viewer.hasImage {
            let histogram = viewer.histogram
            func points(_ bins: [Float]) -> [Float] {
                var p: [Float] = []
                p.reserveCapacity(bins.count * 2)
                for (index, value) in bins.enumerated() {
                    // A square root lifts small counts so quiet parts stay visible.
                    p.append(box.x + Float(index) / Float(max(bins.count - 1, 1)) * box.w)
                    p.append(box.maxY - min(max(value, 0), 1).squareRoot() * box.h)
                }
                return p
            }
            window.area(points(histogram.red), base: box.maxY, 0xCC3333BF, add: true)
            window.area(points(histogram.green), base: box.maxY, 0x29AD3DBF, add: true)
            window.area(points(histogram.blue), base: box.maxY, 0x3D57E6BF, add: true)
        }
        window.popClip()
        window.frame(box, radius: Theme.radiusControl, line: 1, Theme.ring)
    }

    // MARK: Parts of a page

    /// The heading of a group of controls. Its Reset is always there, and comes alive
    /// once something in the group has been changed. True when Reset was clicked.
    func heading(_ column: inout Column, _ title: String, reset id: String? = nil, modified: Bool = false, enabled: Bool = true) -> Bool {
        column.y += Theme.x2
        let row = column.row()
        ui.label(title, row, weight: Theme.semibold, Theme.textPrimary)
        guard let id else { return false }
        return ui.button(id, "Reset", Box(x: row.maxX - 44, y: row.y + 3, w: 52, h: row.h - 6), kind: .quiet, enabled: enabled && modified, size: 12)
    }

    func endSection(_ column: inout Column) {
        column.y += Theme.x4 - Theme.x1
        window.fill(Box(x: column.x - Theme.x4, y: column.y, w: column.w + Theme.x4 * 2, h: 1), Theme.hairline)
        column.y += 1
    }

    /// A name on the left and a box for its control in the rest of the row.
    private func labeled(_ column: inout Column, _ title: String, enabled: Bool = true) -> Box {
        let row = column.row()
        ui.label(title, Box(x: row.x, y: row.y, w: Theme.rowLabel, h: row.h), enabled ? Theme.textSecondary : Theme.textDisabled)
        return Box(x: row.x + Theme.rowLabel + Theme.x2, y: row.y, w: row.w - Theme.rowLabel - Theme.x2, h: row.h)
    }

    /// One adjustment of the grade: name, slider and value. All of a drag is one step
    /// for Undo.
    func gradeSlider(_ column: inout Column, _ id: String, _ title: String, _ path: WritableKeyPath<GradeSettings, Double>,
                             range: ClosedRange<Double> = -100...100, standard: Double = 0, decimals: Int = 0, enabled: Bool = true) {
        let moved = ui.sliderRow(id, title, column.row(), value: model.grade[keyPath: path], range: range, standard: standard,
                                 decimals: decimals, enabled: enabled)
        track(id) {
            if let moved {
                // To the step that is shown, so that the number says what is set.
                let step = pow(10, Double(decimals))
                model.change { $0[keyPath: path] = (moved * step).rounded() / step }
            }
        }
    }

    /// Makes the changes a control brings while it is held into one step for Undo.
    func track(_ id: String, _ body: () -> Void) {
        if ui.active == id, ui.pressed {
            model.beginInteraction()
        }
        body()
        if ui.active == id, ui.released {
            model.endInteraction()
        }
    }

    /// A menu of a few named choices under a dropdown.
    private func choose<T: Equatable>(_ id: String, _ box: Box, _ options: [T], current: T, title: (T) -> String, enabled: Bool = true,
                                      apply: @escaping (T) -> Void) {
        guard ui.dropdown(id, title(current), box, enabled: enabled) else { return }
        let entries = options.enumerated().map { MenuEntry.item(title($1), $0 + 1, checked: $1 == current) }
        ui.later.append { [self] in
            let chosen = window.popup(entries, x: box.x, y: box.maxY + 2)
            if chosen > 0, chosen <= options.count {
                apply(options[chosen - 1])
            }
        }
    }

    /// A dropdown of the LUT library, with a first entry for "no LUT" and the import commands.
    private func lutDropdown(_ id: String, _ box: Box, none: String, selection: String?, enabled: Bool, apply: @escaping (String?) -> Void) {
        let names = model.lutNames
        let title = selection.map { names.contains($0) ? $0 : "\($0) (missing)" } ?? none
        guard ui.dropdown(id, title, box, enabled: enabled) else { return }
        var entries: [MenuEntry] = [.item(none, 1, checked: selection == nil)]
        if !names.isEmpty {
            entries.append(.separator)
            for (index, name) in names.enumerated() {
                entries.append(.item(name, 10 + index, checked: name == selection))
            }
        }
        entries.append(.separator)
        entries.append(.item("Import LUT…", 2))
        entries.append(.item("Show LUT Folder", 3))
        ui.later.append { [self] in
            let chosen = window.popup(entries, x: box.x, y: box.maxY + 2)
            switch chosen {
            case 1: apply(nil)
            case 2:
                if let name = importLUTs().first {
                    apply(name)
                }
            case 3: Window.reveal(model.library.lutFolder)
            case 10...: 
                if chosen - 10 < names.count {
                    apply(names[chosen - 10])
                }
            default: break
            }
        }
    }

    // MARK: The Grade page

    private func inputSection(_ column: inout Column, enabled: Bool) {
        let input = model.grade.input
        _ = heading(&column, "Input")
        // The raw profile is offered for the files the app develops itself.
        let develops = model.selectedItem?.isDevelopable ?? false
        let profiles = InputProfile.allCases.filter { $0 != .nikonRaw || develops || input.profile == .nikonRaw }
        choose("input.profile", labeled(&column, "Profile", enabled: enabled), profiles, current: input.profile, title: \.displayName,
               enabled: enabled) { [self] profile in
            model.change { $0.input.profile = profile }
        }
        lutDropdown("input.conversion", labeled(&column, "Conversion", enabled: enabled), none: input.profile.isLog ? "Built-in" : "None",
                    selection: input.conversion == .lut ? input.conversionLUT : nil, enabled: enabled) { [self] name in
            model.change { grade in
                if let name {
                    grade.input.conversion = .lut
                    grade.input.conversionLUT = name
                } else {
                    grade.input.conversion = .builtIn
                }
            }
        }
        // Always a row in this place, simply unavailable when it does not apply, so the
        // rows below never jump. A raw file has its Picture Control here: the camera's
        // own look, which a conversion LUT comes after.
        if input.profile == .nikonRaw {
            choose("input.picture", labeled(&column, "Picture", enabled: enabled), PictureControl.allCases, current: input.pictureControl,
                   title: \.displayName, enabled: enabled) { [self] control in
                model.change { $0.input.pictureControl = control }
            }
        } else {
            let applies = enabled && input.profile.isLog && input.conversion == .builtIn
            choose("input.gamut", labeled(&column, "Gamut", enabled: applies), InputGamut.allCases, current: input.gamut, title: \.displayName,
                   enabled: applies) { [self] gamut in
                model.change { $0.input.gamut = gamut }
            }
        }
        if let camera = model.selectedItem?.memoryKey {
            ui.label("Remembered for \(camera)", column.row(20), size: 11, weight: Theme.regular, Theme.textQuiet)
        }
        endSection(&column)
    }

    /// Takes the bend of a GoPro's lens out of the picture.
    private func lensSection(_ column: inout Column, enabled: Bool) {
        let lens = model.grade.lens
        // A photo does not say which lens setting it was shot with: it starts as shot.
        let start = LensSettings()
        let usual = LensSettings(mode: lens.mode)
        if heading(&column, "Lens", reset: "lens.reset", modified: lens != start, enabled: enabled) {
            model.change { $0.lens = start }
        }
        choose("lens.mode", labeled(&column, "Straighten", enabled: enabled), LensMode.allCases, current: lens.mode, title: \.displayName,
               enabled: enabled) { [self] mode in
            // Each lens has its own framing to start from. Choosing the one already in
            // use changes nothing.
            if mode != model.grade.lens.mode {
                model.change { $0.lens = LensSettings(mode: mode) }
            }
        }
        let straightens = enabled && lens.mode != .off
        gradeSlider(&column, "lens.amount", "Amount", \.lens.amount, range: 0...100, standard: usual.amount, enabled: straightens)
        gradeSlider(&column, "lens.zoom", "Zoom", \.lens.zoom, range: 0...100, standard: usual.zoom, enabled: straightens)
        endSection(&column)
    }

    private func lightSection(_ column: inout Column, enabled: Bool) {
        let basic = model.grade.basic
        let fresh = BasicSettings()
        let modified = basic.exposure != fresh.exposure || basic.contrast != fresh.contrast
            || basic.highlights != fresh.highlights || basic.shadows != fresh.shadows
            || basic.whites != fresh.whites || basic.blacks != fresh.blacks
        if heading(&column, "Light", reset: "light.reset", modified: modified, enabled: enabled) {
            model.change { grade in
                grade.basic.exposure = fresh.exposure
                grade.basic.contrast = fresh.contrast
                grade.basic.highlights = fresh.highlights
                grade.basic.shadows = fresh.shadows
                grade.basic.whites = fresh.whites
                grade.basic.blacks = fresh.blacks
            }
        }
        gradeSlider(&column, "light.exposure", "Exposure", \.basic.exposure, range: -5...5, decimals: 2, enabled: enabled)
        gradeSlider(&column, "light.contrast", "Contrast", \.basic.contrast, enabled: enabled)
        gradeSlider(&column, "light.highlights", "Highlights", \.basic.highlights, enabled: enabled)
        gradeSlider(&column, "light.shadows", "Shadows", \.basic.shadows, enabled: enabled)
        gradeSlider(&column, "light.whites", "Whites", \.basic.whites, enabled: enabled)
        gradeSlider(&column, "light.blacks", "Blacks", \.basic.blacks, enabled: enabled)
        endSection(&column)
    }

    private func colourSection(_ column: inout Column, enabled: Bool) {
        let basic = model.grade.basic
        let modified = basic.temperature != 0 || basic.tint != 0 || basic.saturation != 0 || basic.vibrance != 0
        if heading(&column, "Colour", reset: "colour.reset", modified: modified, enabled: enabled) {
            model.change { grade in
                grade.basic.temperature = 0
                grade.basic.tint = 0
                grade.basic.saturation = 0
                grade.basic.vibrance = 0
            }
        }
        gradeSlider(&column, "colour.temperature", "Temperature", \.basic.temperature, enabled: enabled)
        gradeSlider(&column, "colour.tint", "Tint", \.basic.tint, enabled: enabled)
        gradeSlider(&column, "colour.saturation", "Saturation", \.basic.saturation, enabled: enabled)
        gradeSlider(&column, "colour.vibrance", "Vibrance", \.basic.vibrance, enabled: enabled)
        endSection(&column)
    }

    /// One colour of the picture at a time: its hue, how strong it is and how bright.
    private func mixerSection(_ column: inout Column, enabled: Bool) {
        let mixer = model.grade.mixer
        if heading(&column, "Colour mixer", reset: "mixer.reset", modified: !mixer.isNeutral, enabled: enabled) {
            model.change { $0.mixer = MixerSettings() }
        }
        // The one being changed has a ring, and a dot marks each that has been changed,
        // so the row shows at a glance what the mixer is doing.
        let row = column.row()
        let bands = MixerBand.allCases
        let cell = (row.w + Theme.x4) / Float(bands.count)
        for (index, band) in bands.enumerated() {
            let cx = row.x - Theme.x2 + cell * (Float(index) + 0.5), cy = row.y + 10
            let id = "mixer.\(band.rawValue)"
            let area = Box(x: cx - cell / 2, y: row.y, w: cell, h: row.h)
            let hot = enabled && ui.hot(id, area)
            window.ellipse(cx, cy, radius: 7, UI.hue(band.hue / 360, enabled ? 1 : 0.2, saturation: 0.72, brightness: 0.95))
            if enabled, band == model.mixerBand || hot {
                // A ring a little way off the colour.
                let ring = band == model.mixerBand ? Theme.active : Theme.textDisabled
                for step in 0..<40 {
                    let a0 = Float(step) / 40 * 2 * .pi, a1 = Float(step + 1) / 40 * 2 * .pi + 0.02
                    window.line(cx + cos(a0) * 10, cy + sin(a0) * 10, cx + cos(a1) * 10, cy + sin(a1) * 10, width: 1.5, ring)
                }
            }
            if !mixer[band].isNeutral {
                window.ellipse(cx, row.y + 25, radius: 1.5, enabled ? Theme.textTertiary : Theme.textDisabled)
            }
            if ui.click(id, area, enabled: enabled) {
                model.mixerBand = band
            }
        }
        let band = model.mixerBand
        gradeSlider(&column, "mixer.hue", "Hue", \.mixer[band].hue, enabled: enabled)
        gradeSlider(&column, "mixer.saturation", "Saturation", \.mixer[band].saturation, enabled: enabled)
        gradeSlider(&column, "mixer.brightness", "Brightness", \.mixer[band].brightness, enabled: enabled)
        endSection(&column)
    }

    private func wheelsSection(_ column: inout Column, enabled: Bool) {
        if heading(&column, "Colour wheels", reset: "wheels.reset", modified: model.grade.wheels != WheelSettings(), enabled: enabled) {
            model.change { $0.wheels = WheelSettings() }
        }
        let size: Float = 88
        let top = column.y + Theme.x1
        let wheels: [(String, String, WritableKeyPath<GradeSettings, ColorWheel>)] = [
            ("shadows", "Shadows", \.wheels.shadows), ("midtones", "Midtones", \.wheels.midtones), ("highlights", "Highlights", \.wheels.highlights),
        ]
        for (index, wheel) in wheels.enumerated() {
            let x = column.x + (column.w - size) * Float(index) / 2
            let value = model.grade[keyPath: wheel.2]
            ui.label(wheel.1, Box(x: x, y: top, w: size, h: 16), size: 11, align: .center, enabled ? Theme.textTertiary : Theme.textDisabled)
            let id = "wheels.\(wheel.0)"
            let moved = ui.wheel(id, Box(x: x, y: top + 20, w: size, h: size), x: value.x, y: value.y, enabled: enabled)
            track(id) {
                if let moved {
                    model.change { $0[keyPath: wheel.2] = ColorWheel(x: moved.x, y: moved.y, level: value.level) }
                }
            }
            // Below each wheel, how bright its part of the picture is.
            let levelID = id + ".level"
            let level = ui.slider(levelID, Box(x: x, y: top + 20 + size + Theme.x1, w: size, h: 20), value: value.level, range: -100...100,
                                  standard: 0, enabled: enabled)
            track(levelID) {
                if let level {
                    model.change { $0[keyPath: wheel.2].level = level.rounded() }
                }
            }
        }
        column.y = top + 20 + size + Theme.x1 + 20 + Theme.x1
        endSection(&column)
    }

    private func lookSection(_ column: inout Column, enabled: Bool) {
        let look = model.grade.look
        if heading(&column, "Look", reset: "look.reset", modified: look != LookSettings(), enabled: enabled) {
            model.change { $0.look = LookSettings() }
        }
        lutDropdown("look.lut", labeled(&column, "LUT", enabled: enabled), none: "None", selection: look.lut, enabled: enabled) { [self] name in
            model.change { $0.look.lut = name }
        }
        gradeSlider(&column, "look.intensity", "Intensity", \.look.intensity, range: 0...100, standard: 100, enabled: enabled && look.lut != nil)
        endSection(&column)
    }
}
