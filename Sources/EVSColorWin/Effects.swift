import EVSColorCore
import EVSColorD3D
import Foundation

extension App {
    // MARK: The Effects page

    func effectsPage(_ column: inout Column, enabled: Bool) {
        // A photo does not move: what needs frames in a row is for video.
        let isVideo = model.selectedIsVideo
        let videoOnly: String? = isVideo ? nil : "Video only"

        effect(&column, "blur", "Blur", \.blur, enabled: enabled) { column in
            style(&column, "blur.style", BlurStyle.allCases, \.blur.style, title: \.displayName)
            amount(&column, "blur", \.blur)
            // Settings that do not apply to the style stay in place, unavailable.
            let hasCenter = model.grade.blur.style.hasCenter
            gradeSlider(&column, "blur.angle", "Angle", \.blur.angle, range: -90...90, enabled: !hasCenter)
            note(&column, hasCenter ? "Drag the ring on the picture to move the centre" : "Streaks along one line")
        }
        effect(&column, "echo", "Echo", \.echo, unavailable: videoOnly, enabled: enabled) { column in
            amount(&column, "echo", \.echo)
            gradeSlider(&column, "echo.spacing", "Spacing", \.echo.spacing, range: 0...100, standard: EchoSettings.starting.spacing)
            gradeSlider(&column, "echo.copies", "Copies", \.echo.copies, range: 1...Double(EchoSettings.maxCopies),
                        standard: EchoSettings.starting.copies)
        }
        effect(&column, "shake", "Camera shake", \.shake, unavailable: videoOnly, enabled: enabled) { column in
            style(&column, "shake.style", ShakeStyle.allCases, \.shake.style, title: \.displayName)
            amount(&column, "shake", \.shake)
            gradeSlider(&column, "shake.speed", "Speed", \.shake.speed, range: 0...100, standard: ShakeSettings.starting.speed)
            note(&column, "Zooms in just enough to hide the edges")
        }
        speedSection(&column, enabled: enabled)
        effect(&column, "glow", "Glow", \.glow, enabled: enabled) { column in
            amount(&column, "glow", \.glow)
            gradeSlider(&column, "glow.threshold", "Threshold", \.glow.threshold, range: 0...100, standard: 60)
            gradeSlider(&column, "glow.radius", "Radius", \.glow.radius, range: 0...100, standard: 50)
        }
        effect(&column, "haze", "Haze", \.haze, enabled: enabled) { column in
            amount(&column, "haze", \.haze)
            gradeSlider(&column, "haze.size", "Size", \.haze.size, range: 0...100, standard: HazeSettings.starting.size)
        }
        effect(&column, "leaks", "Light leaks", \.leaks, enabled: enabled) { column in
            amount(&column, "leaks", \.leaks)
            gradeSlider(&column, "leaks.size", "Size", \.leaks.size, range: 0...100, standard: LeakSettings.starting.size)
            gradeSlider(&column, "leaks.speed", "Speed", \.leaks.speed, range: 0...100, standard: LeakSettings.starting.speed, enabled: isVideo)
            gradeSlider(&column, "leaks.variation", "Variation", \.leaks.variation, range: 1...20, standard: 1)
        }
        effect(&column, "split", "Colour split", \.colorSplit, enabled: enabled) { column in
            style(&column, "split.style", ColorSplitStyle.allCases, \.colorSplit.style, title: \.displayName)
            amount(&column, "split", \.colorSplit)
        }
        effect(&column, "glitch", "Glitch", \.glitch, enabled: enabled) { column in
            style(&column, "glitch.style", GlitchStyle.allCases, \.glitch.style, title: \.displayName)
            amount(&column, "glitch", \.glitch)
            // Finer or coarser damage, with as much of the picture damaged as before.
            gradeSlider(&column, "glitch.size", "Size", \.glitch.size, range: 0...100, standard: GlitchSettings.starting.size)
            gradeSlider(&column, "glitch.frequency", "How often", \.glitch.frequency, range: 0...100,
                        standard: GlitchSettings.starting.frequency, enabled: isVideo)
            gradeSlider(&column, "glitch.variation", "Variation", \.glitch.variation, range: 1...20, standard: 1)
        }
        effect(&column, "film", "Old film", \.film, enabled: enabled) { column in
            gradeSlider(&column, "film.dust", "Dust", \.film.dust, range: 0...100, standard: FilmSettings.starting.dust)
            gradeSlider(&column, "film.size", "Size", \.film.size, range: 0...100, standard: FilmSettings.starting.size)
            // A single picture neither flickers nor wobbles.
            gradeSlider(&column, "film.flicker", "Flicker", \.film.flicker, range: 0...100, standard: FilmSettings.starting.flicker, enabled: isVideo)
            gradeSlider(&column, "film.wobble", "Wobble", \.film.wobble, range: 0...100, standard: FilmSettings.starting.wobble, enabled: isVideo)
            gradeSlider(&column, "film.variation", "Variation", \.film.variation, range: 1...20, standard: 1)
        }
        effect(&column, "blurVignette", "Blur vignette", \.blurVignette, enabled: enabled) { column in
            amount(&column, "blurVignette", \.blurVignette)
            gradeSlider(&column, "blurVignette.size", "Size", \.blurVignette.size, range: 0...100, standard: 50)
            gradeSlider(&column, "blurVignette.feather", "Feather", \.blurVignette.feather, range: 0...100, standard: 50)
        }
        effect(&column, "vignette", "Vignette", \.vignette, enabled: enabled) { column in
            amount(&column, "vignette", \.vignette, range: -100...100)
            gradeSlider(&column, "vignette.size", "Size", \.vignette.size, range: 0...100, standard: 50)
            gradeSlider(&column, "vignette.feather", "Feather", \.vignette.feather, range: 0...100, standard: 50)
        }
        effect(&column, "noise", "Noise", \.noise, enabled: enabled) { column in
            amount(&column, "noise", \.noise)
            gradeSlider(&column, "noise.size", "Size", \.noise.size, range: 0...100, standard: NoiseSettings.starting.size)
            gradeSlider(&column, "noise.color", "Colour", \.noise.color, range: 0...100, standard: NoiseSettings.starting.color)
        }
        effect(&column, "grain", "Grain", \.grain, enabled: enabled) { column in
            amount(&column, "grain", \.grain)
            gradeSlider(&column, "grain.size", "Size", \.grain.size, range: 0...100, standard: 30)
        }
    }

    /// One effect: a row with a switch, and its settings underneath while it is on.
    /// Switching it off keeps the settings, to compare with and without.
    private func effect<Effect: EffectSettings>(_ column: inout Column, _ id: String, _ title: String,
                                                _ path: WritableKeyPath<GradeSettings, Effect>, unavailable: String? = nil, enabled: Bool,
                                                content: (inout Column) -> Void) {
        let value = model.grade[keyPath: path]
        let usable = enabled && unavailable == nil
        // Dragging Amount down to nothing must not pull the slider out from under the
        // pointer: the settings stay open until the drag is over.
        if value.isOn {
            openEffects.insert(id)
        } else if !model.isInteracting {
            openEffects.remove(id)
        }
        let isOpen = usable && (value.isOn || value.enabled && openEffects.contains(id))
        column.y += Theme.x1
        let row = column.row()
        ui.label(title, row, weight: Theme.semibold, usable ? Theme.textPrimary : Theme.textDisabled)
        let toggle = Box(x: row.maxX - 32, y: row.y, w: 32, h: row.h)
        if ui.toggle(id + ".on", toggle, isOn: usable && value.isOn, enabled: usable) {
            let on = !value.isOn
            model.change { $0[keyPath: path].setOn(on) }
        }
        if let unavailable {
            ui.label(unavailable, Box(x: row.x, y: row.y, w: row.w - 40, h: row.h), size: 11, weight: Theme.regular, align: .right, Theme.textQuiet)
        } else if isOpen {
            if ui.button(id + ".reset", "Reset", Box(x: toggle.x - 56, y: row.y + 3, w: 52, h: row.h - 6), kind: .quiet,
                         enabled: value != .starting, size: 12) {
                model.change { $0[keyPath: path] = .starting }
            }
        }
        if isOpen {
            content(&column)
            column.y += Theme.x2
        }
        window.fill(Box(x: column.x - Theme.x4, y: column.y, w: column.w + Theme.x4 * 2, h: 1), Theme.hairline)
        column.y += 1
    }

    private func amount<Effect: EffectSettings>(_ column: inout Column, _ id: String, _ path: WritableKeyPath<GradeSettings, Effect>,
                                                range: ClosedRange<Double> = 0...100) {
        gradeSlider(&column, id + ".amount", "Amount", path.appending(path: \.amount), range: range, standard: Effect.starting.amount)
    }

    /// A choice between the few kinds an effect comes in.
    private func style<T: Equatable>(_ column: inout Column, _ id: String, _ options: [T], _ path: WritableKeyPath<GradeSettings, T>,
                                     title: (T) -> String) {
        let current = model.grade[keyPath: path]
        if let chosen = ui.segmented(id, options.map(title), selected: options.firstIndex(of: current) ?? 0, column.row()) {
            model.change { $0[keyPath: path] = options[chosen] }
        }
        column.y += Theme.x1
    }

    /// A line of small print under a group of controls.
    private func note(_ column: inout Column, _ text: String) {
        ui.label(text, column.row(18), size: 11, weight: Theme.regular, Theme.textQuiet)
    }
}
