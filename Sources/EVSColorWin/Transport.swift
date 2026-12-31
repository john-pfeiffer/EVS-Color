import EVSColorCore
import EVSColorD3D
import EVSMedia
import Foundation

extension App {
    // MARK: Play, frame step and scrub for the clip on show

    private enum Glyph {
        case play, pause, back, forward
    }

    /// A triangle that points right, or left.
    private func triangle(from x0: Float, to x1: Float, midY: Float, half: Float, _ color: Paint) {
        window.area([x0, midY - half, x1, midY], base: midY, color)
        window.area([x0, midY + half, x1, midY], base: midY, color)
    }

    private func glyphButton(_ id: String, _ glyph: Glyph, _ box: Box, enabled: Bool) -> Bool {
        let clicked = ui.button(id, "", box, kind: .quiet, enabled: enabled)
        let color = !enabled ? Theme.textDisabled : ui.hot(id, box) ? Theme.textPrimary : Theme.textSecondary
        let cx = box.midX, cy = box.midY
        switch glyph {
        case .play:
            // A little to the right of the middle, where it looks centred.
            triangle(from: cx - 4, to: cx + 7, midY: cy, half: 7, color)
        case .pause:
            window.fill(Box(x: cx - 5.5, y: cy - 6.5, w: 4, h: 13), radius: 1, color)
            window.fill(Box(x: cx + 1.5, y: cy - 6.5, w: 4, h: 13), radius: 1, color)
        case .back:
            window.fill(Box(x: cx - 6, y: cy - 5.5, w: 2.5, h: 11), radius: 1, color)
            triangle(from: cx + 6, to: cx - 2.5, midY: cy, half: 5.5, color)
        case .forward:
            triangle(from: cx - 6, to: cx + 2.5, midY: cy, half: 5.5, color)
            window.fill(Box(x: cx + 3.5, y: cy - 5.5, w: 2.5, h: 11), radius: 1, color)
        }
        return clicked
    }

    func drawTransport(_ bar: Box) {
        guard let player = model.player else { return }
        window.fill(bar, Theme.background)
        window.fill(Box(x: bar.x, y: bar.y, w: bar.w, h: 1), Theme.hairline)
        let enabled = model.exportJob == nil
        let y = bar.y + (bar.h - Theme.control) / 2
        var x = bar.x + Theme.x2
        func place(_ width: Float) -> Box {
            let box = Box(x: x, y: y, w: width, h: Theme.control)
            x += width + Theme.x1
            return box
        }
        // After the frame: showing another frame is Direct3D's work.
        if glyphButton("transport.back", .back, place(Theme.control), enabled: enabled) {
            ui.later.append { [self] in model.stepFrame(-1) }
        }
        // Play and pause share one button and one size, so nothing moves when the
        // glyph changes.
        if glyphButton("transport.play", player.isPlaying ? .pause : .play, place(Theme.control), enabled: enabled) {
            ui.later.append { [self] in model.togglePlay() }
        }
        if glyphButton("transport.forward", .forward, place(Theme.control), enabled: enabled) {
            ui.later.append { [self] in model.stepFrame(1) }
        }
        x += Theme.x1
        // Digits of one width in a box of one width: the scrubber never changes length
        // while the time runs.
        let clock = place(64)
        ui.label(player.timecode(player.time), clock, size: 12, weight: Theme.regular, align: .right, Theme.textPrimary)
        ui.mark("transport.time", clock)
        x += Theme.x1
        let length = player.timecode(player.duration)
        let lengthWidth = window.textWidth(length, size: 12, weight: Theme.regular) + 2
        let track = Box(x: x, y: y, w: max(bar.maxX - Theme.x4 - lengthWidth - Theme.x2 - x, 40), h: Theme.control)
        ui.label(length, Box(x: track.maxX + Theme.x2, y: y, w: lengthWidth, h: Theme.control), size: 12, weight: Theme.regular, align: .right,
                 Theme.textQuiet)

        // The markers first: where one lies over the scrubber's line, it is the marker
        // that is taken hold of.
        speedMarkers(over: track, duration: player.duration, enabled: enabled)
        let moved = ui.slider("transport.scrub", track, value: player.time, range: 0...max(player.duration, 0.01), standard: 0,
                              enabled: enabled, resets: false)
        // While the handle is held the clip stands still, and plays on afterwards if it
        // was playing.
        if ui.active == "transport.scrub", ui.pressed {
            model.beginScrub()
        }
        if let moved {
            model.seek(to: moved)
        }
        if ui.active == "transport.scrub", ui.released {
            model.endScrub()
        }
    }

    /// The stretch of the clip that changes speed, shown above the scrubber's line as a
    /// bracket: a line over the stretch and a marker at each end, which can be dragged.
    private func speedMarkers(over track: Box, duration: Double, enabled: Bool) {
        let speed = model.grade.speed
        guard speed.enabled, speed.end > speed.start, duration > 0 else { return }
        // The scrubber's handle is this far in from either end of the line at its limits.
        let inset: Float = 6
        let left = track.x + inset, usable = max(track.w - inset * 2, 1)
        func place(_ time: Double) -> Float {
            left + Float(min(max(time / duration, 0), 1)) * usable
        }
        let from = place(speed.start), to = place(speed.end)
        window.fill(Box(x: from, y: track.midY - 10, w: max(to - from, 2), h: 2), radius: 1, speed.isOn ? Theme.textQuiet : Theme.textDisabled)
        for (marker, at, id) in [(SpeedMarker.start, from, "speed.marker.start"), (SpeedMarker.end, to, "speed.marker.end")] {
            // Larger than the mark, and clear of the scrubber's handle below it.
            let target = Box(x: at - 7, y: track.midY - 18, w: 14, h: 14)
            let hot = enabled && ui.hot(id, target)
            if enabled, ui.holds(id, target) {
                if ui.pressed {
                    model.beginInteraction()
                    model.beginScrub()
                }
                let time = Double((ui.px - left) / usable) * duration
                let now = marker == .start ? speed.start : speed.end
                if ui.isDown, abs(time - now) > 1e-4 {
                    model.setSpeedMarker(marker, to: time, dragging: true)
                    // The frame the marker is on, to place it by.
                    let moved = model.grade.speed
                    model.seek(to: marker == .start ? moved.start : moved.end)
                }
                if ui.released {
                    model.endInteraction()
                    model.endScrub()
                }
            }
            let lit = hot || ui.active == id
            let w: Float = lit ? 3 : 2
            window.fill(Box(x: at - w / 2, y: track.midY - 15.5, w: w, h: 9), radius: 1, lit ? Theme.active : Theme.textSecondary)
        }
    }

    // MARK: The speed ramp, on the Effects page

    /// Slow or fast motion over a stretch of the clip. Laid out like an effect, but its
    /// markers are moments of this one clip, so it is not copied with the effects.
    func speedSection(_ column: inout Column, enabled: Bool) {
        let speed = model.grade.speed
        let player = model.player
        let usable = enabled && player != nil
        let isOpen = usable && speed.enabled
        // Reset leaves the switch and the markers alone.
        let fresh = speed.cleared
        column.y += Theme.x1
        let row = column.row()
        ui.label("Speed ramp", row, weight: Theme.semibold, usable ? Theme.textPrimary : Theme.textDisabled)
        let toggle = Box(x: row.maxX - 32, y: row.y, w: 32, h: row.h)
        if ui.toggle("speed.on", toggle, isOn: isOpen, enabled: usable) {
            let on = !isOpen
            model.setSpeedOn(on)
        }
        if player == nil {
            ui.label("Video only", Box(x: row.x, y: row.y, w: row.w - 40, h: row.h), size: 11, weight: Theme.regular, align: .right, Theme.textQuiet)
        } else if isOpen {
            if ui.button("speed.reset", "Reset", Box(x: toggle.x - 56, y: row.y + 3, w: 52, h: row.h - 6), kind: .quiet, enabled: speed != fresh,
                         size: 12) {
                model.change { $0.speed = fresh }
            }
        }
        if isOpen, let player {
            let shapes = SpeedShape.allCases
            if let chosen = ui.segmented("speed.shape", shapes.map(\.displayName), selected: shapes.firstIndex(of: speed.shape) ?? 0, column.row()) {
                model.change { $0.speed.shape = shapes[chosen] }
            }
            column.y += Theme.x1
            // In stops, so that half speed is as far from the middle as double.
            speedSlider(&column, speed)
            markerRow(&column, "Start", .start, time: speed.start, player: player)
            markerRow(&column, "End", .end, time: speed.end, player: player)
            if speed.shape == .custom {
                gradeSlider(&column, "speed.rampIn", "Ramp in", \.speed.rampIn, range: 0...100, standard: SpeedSettings().rampIn)
                gradeSlider(&column, "speed.rampOut", "Ramp out", \.speed.rampOut, range: 0...100, standard: SpeedSettings().rampOut)
                gradeSlider(&column, "speed.easing", "Easing", \.speed.easing, range: 0...100, standard: SpeedSettings().easing)
            }
            column.y += Theme.x1
            speedCurve(column.row(52), speed)
            if let ramp = model.speedRamp {
                small(&column, "Plays for \(player.timecode(ramp.playedDuration)), from \(player.timecode(ramp.duration))")
            } else if speed.stops == 0 {
                small(&column, "At this speed nothing changes")
            }
            small(&column, "Drag the markers over the timeline, or press I and O")
            column.y += Theme.x2
        }
        window.fill(Box(x: column.x - Theme.x4, y: column.y, w: column.w + Theme.x4 * 2, h: 1), Theme.hairline)
        column.y += 1
    }

    private func small(_ column: inout Column, _ text: String) {
        ui.label(text, column.row(18), size: 11, weight: Theme.regular, Theme.textQuiet)
    }

    /// The speed the stretch reaches: set in stops, shown as a factor.
    private func speedSlider(_ column: inout Column, _ speed: SpeedSettings) {
        let b = column.row()
        let id = "speed.stops"
        ui.label("Speed", Box(x: b.x, y: b.y, w: Theme.rowLabel, h: b.h), Theme.textSecondary)
        let track = Box(x: b.x + Theme.rowLabel + Theme.x2, y: b.y, w: b.w - Theme.rowLabel - Theme.rowValue - Theme.x2 * 2, h: b.h)
        let moved = ui.slider(id, track, value: speed.stops, range: SpeedSettings.stopsRange, standard: SpeedSettings().stops)
        self.track(id) {
            if let moved {
                model.change { $0.speed.stops = (moved * 100).rounded() / 100 }
            }
        }
        ui.label(String(format: "%.2f\u{00D7}", pow(2, moved ?? speed.stops)), Box(x: b.maxX - Theme.rowValue - 6, y: b.y, w: Theme.rowValue + 6, h: b.h),
                 weight: Theme.regular, align: .right, Theme.textTertiary)
    }

    /// One end of the stretch: when it is, and a button that moves it to where the clip is now.
    private func markerRow(_ column: inout Column, _ title: String, _ marker: SpeedMarker, time: Double, player: Player) {
        let row = column.row()
        ui.label(title, Box(x: row.x, y: row.y, w: Theme.rowLabel, h: row.h), Theme.textSecondary)
        ui.label(player.timecode(time), Box(x: row.x + Theme.rowLabel + Theme.x2, y: row.y, w: 80, h: row.h), weight: Theme.regular, Theme.textPrimary)
        if ui.button("speed.set.\(title.lowercased())", "Set here", Box(x: row.maxX - 72, y: row.y + 2, w: 72, h: row.h - 4), size: 12) {
            model.setSpeedMarker(marker)
        }
    }

    /// The speed over the stretch, with a little of the clip on either side: a line that
    /// dips where the clip slows down and rises where it speeds up.
    private func speedCurve(_ box: Box, _ speed: SpeedSettings) {
        window.fill(box, radius: Theme.radiusInner, Theme.raised)
        // The stretch takes the middle; a seventh of the width on either side is the
        // clip before and after it.
        let lead = box.w / 7, span = box.w - lead * 2
        let mid = box.midY, reach = box.h / 2 - 6
        // A small change of speed is drawn larger than it is, so that its shape can be
        // read: twice as fast is more than half the way up to eight times.
        let most = abs(log2(speed.factor)), top = SpeedSettings.stopsRange.upperBound
        let scale = most > 0 ? (min(most / top, 1)).squareRoot() / most : 0
        window.line(box.x, mid, box.maxX, mid, width: 1, Theme.surfaceRaised)
        for x in [box.x + lead, box.x + lead + span] {
            var y = box.y + 4
            while y < box.maxY - 4 {
                window.line(x, y, x, min(y + 2, box.maxY - 4), width: 1, Theme.surfaceRaised)
                y += 4
            }
        }
        let steps = 96
        var points: [Float] = [box.x, mid, box.x + lead, mid]
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let stops = log2(speed.factor) * speed.weight(t)
            points.append(box.x + lead + span * Float(t))
            points.append(mid - reach * Float(stops * scale))
        }
        points.append(contentsOf: [box.x + lead + span, mid, box.maxX, mid])
        // Filled towards the normal speed, which shows at a glance whether it is slower
        // or faster.
        window.area(points, base: mid, 0xD2D2D224)
        for i in stride(from: 0, to: points.count - 2, by: 2) {
            window.line(points[i], points[i + 1], points[i + 2], points[i + 3], width: 1.5, Theme.textSecondary)
        }
    }
}
