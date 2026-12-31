import EVSColorCore
import EVSColorD3D
import Foundation

/// A point on the picture that can be dragged.
enum PictureHandle: Equatable {
    case mask(MaskHandle)
    case blurCenter
}

extension App {
    // MARK: Handles on the picture

    /// The selected mask, while the Masks page is open: only then is it outlined and can
    /// it be dragged, so that it never gets in the way of judging the picture.
    var editableMask: MaskLayer? {
        inspectorTab == 2 && isInspectorInView && !model.showOriginal ? model.selectedMask : nil
    }

    /// The mask whose area the picture shows in red.
    var overlayMask: UUID? {
        model.showMaskOverlay ? editableMask?.id : nil
    }

    /// The centre of a zoom or spin blur while the Effects page is open.
    private var editableBlurCenter: MaskPoint? {
        let blur = model.grade.blur
        guard inspectorTab == 1, isInspectorInView, !model.showOriginal, blur.isOn, blur.style.hasCenter else { return nil }
        return MaskPoint(x: blur.centerX, y: blur.centerY)
    }

    private func pictureHandles() -> [(handle: PictureHandle, point: MaskPoint)] {
        guard viewer.hasImage else { return [] }
        if let mask = editableMask {
            return MaskGeometry.handles(for: mask, aspect: viewer.imageAspect).map { (.mask($0.handle), $0.point) }
        }
        if let center = editableBlurCenter {
            return [(.blurCenter, center)]
        }
        return []
    }

    /// Where a point of the picture is in the window.
    private func windowPoint(_ p: MaskPoint, in box: Box, scale: Float) -> (x: Float, y: Float)? {
        guard let at = viewer.viewPoint(x: p.x, y: p.y) else { return nil }
        return (box.x + Float(at.x) / scale, box.y + Float(at.y) / scale)
    }

    /// Takes hold of a handle under the pointer and drags it. To be called before the
    /// picture is drawn, and before the picture itself is given the pointer.
    func handleInput(_ box: Box, scale: Float) {
        let handles = pictureHandles()
        hoveredHandle = nil
        var nearest: Float = 14
        var grab: (Float, Float) = (0, 0)
        if ui.isOver(box) || draggedHandle != nil {
            for entry in handles {
                guard let at = windowPoint(entry.point, in: box, scale: scale) else { continue }
                let distance = ((at.x - ui.px) * (at.x - ui.px) + (at.y - ui.py) * (at.y - ui.py)).squareRoot()
                if distance <= nearest {
                    nearest = distance
                    hoveredHandle = entry.handle
                    grab = (at.x - ui.px, at.y - ui.py)
                }
            }
        }
        if ui.pressed, let hoveredHandle, ui.holds("viewer.handle", box) {
            draggedHandle = hoveredHandle
            handleGrab = grab
            model.beginInteraction()
        } else if let dragged = draggedHandle, ui.isDown, ui.holds("viewer.handle", box) {
            let x = Double((ui.px + handleGrab.0 - box.x) * scale), y = Double((ui.py + handleGrab.1 - box.y) * scale)
            if let point = viewer.picturePoint(x: x, y: y) {
                switch dragged {
                case .mask(let part):
                    if let id = model.selectedMaskID {
                        let aspect = viewer.imageAspect
                        model.updateMask(id) { MaskGeometry.move(&$0, handle: part, to: MaskPoint(x: point.x, y: point.y), aspect: aspect) }
                    }
                case .blurCenter:
                    model.change {
                        $0.blur.centerX = min(max(point.x, 0), 1)
                        $0.blur.centerY = min(max(point.y, 0), 1)
                    }
                }
            }
        }
        if draggedHandle != nil, ui.released || !ui.isDown {
            draggedHandle = nil
            model.endInteraction()
        }
    }

    /// Outline and handles of the selected mask, or the centre of a blur.
    func drawHandles(_ box: Box, scale: Float) {
        let handles = pictureHandles()
        guard !handles.isEmpty || editableMask != nil else { return }
        func at(_ p: MaskPoint) -> (x: Float, y: Float) {
            windowPoint(p, in: box, scale: scale) ?? (0, 0)
        }
        // A white line with a dark edge reads on any picture.
        func stroke(_ a: MaskPoint, _ b: MaskPoint, faint: Bool = false) {
            let p = at(a), q = at(b)
            if faint {
                window.line(p.x, p.y, q.x, q.y, width: 1, 0xFFFFFF99)
            } else {
                window.line(p.x, p.y, q.x, q.y, width: 3, 0x00000080)
                window.line(p.x, p.y, q.x, q.y, width: 1.5, 0xFFFFFFF2)
            }
        }
        func polygon(_ points: [MaskPoint], faint: Bool = false) {
            for index in points.indices {
                stroke(points[index], points[(index + 1) % points.count], faint: faint)
            }
        }
        // Lines can run far outside the picture; keep them inside it.
        let corner = at(MaskPoint(x: 0, y: 0)), far = at(MaskPoint(x: 1, y: 1))
        let left = max(box.x, corner.x), top = max(box.y, corner.y)
        let picture = Box(x: left, y: top, w: max(min(box.maxX, far.x) - left, 0), h: max(min(box.maxY, far.y) - top, 0))
        window.pushClip(picture)
        if let mask = editableMask {
            let aspect = viewer.imageAspect
            switch mask.shape {
            case .radial:
                polygon(MaskGeometry.ellipse(for: mask, aspect: aspect))
                let inner = MaskGeometry.innerScale(for: mask)
                if inner > 0.02 {
                    polygon(MaskGeometry.ellipse(for: mask, aspect: aspect, scale: inner), faint: true)
                }
            case .linear:
                for (offset, faint) in [(0.0, false), (mask.radiusX / 2, true), (-mask.radiusX / 2, true)] {
                    let (a, b) = MaskGeometry.line(for: mask, aspect: aspect, offset: offset)
                    stroke(a, b, faint: faint)
                }
            case .none:
                break
            }
        }
        window.popClip()
        window.pushClip(box)
        let active = draggedHandle ?? hoveredHandle
        for entry in handles {
            let center = at(entry.point)
            let isActive = entry.handle == active
            let name: String
            switch entry.handle {
            case .blurCenter: name = "blur"
            case .mask(let part): name = part.rawValue
            }
            ui.mark("handle." + name, Box(x: center.x - 10, y: center.y - 10, w: 20, h: 20))
            if entry.handle == .blurCenter {
                // A ring around it tells the centre of a blur from a mask.
                for step in 0..<48 {
                    let a0 = Float(step) / 48 * 2 * .pi, a1 = Float(step + 1) / 48 * 2 * .pi + 0.02
                    window.line(center.x + cos(a0) * 14, center.y + sin(a0) * 14, center.x + cos(a1) * 14, center.y + sin(a1) * 14, width: 3, 0x00000080)
                    window.line(center.x + cos(a0) * 14, center.y + sin(a0) * 14, center.x + cos(a1) * 14, center.y + sin(a1) * 14, width: 1.5, 0xFFFFFFF2)
                }
            }
            // The handle that moves the whole thing is a little larger than the others.
            let isMain = entry.handle == .mask(.center) || entry.handle == .blurCenter
            let radius: Float = (isMain ? 6 : 5) + (isActive ? 1.5 : 0)
            if isActive {
                window.ellipse(center.x, center.y, radius: radius + 6, 0xFFFFFF38)
            }
            window.ellipse(center.x, center.y, radius: radius + 1.5, 0x00000099)
            window.ellipse(center.x, center.y, radius: radius, 0xFFFFFFFF)
            if isMain {
                window.ellipse(center.x, center.y, radius: 1.5, 0x000000B3)
            }
        }
        window.popClip()
    }

    // MARK: The Masks page

    func masksPage(_ column: inout Column, enabled: Bool) {
        let masks = model.grade.masks
        column.y += Theme.x2
        let head = column.row()
        ui.label("Masks", head, weight: Theme.semibold, enabled ? Theme.textPrimary : Theme.textDisabled)
        ui.label("\(masks.count) of \(GradeSettings.maxMasks)", Box(x: head.x + 48, y: head.y, w: 80, h: head.h), size: 11, weight: Theme.regular,
                 Theme.textQuiet)
        let add = Box(x: head.maxX - 64, y: head.y + 2, w: 64, h: head.h - 4)
        if ui.button("masks.add", "+  Add", add, enabled: enabled && masks.count < GradeSettings.maxMasks, size: 12) {
            ui.later.append { [self] in
                switch window.popup([.item("Radial", 1), .item("Linear gradient", 2), .item("Brightness range", 3)], x: add.x, y: add.maxY + 2) {
                case 1: model.addMask(.radial)
                case 2: model.addMask(.linear)
                case 3: model.addMask(.none)
                default: break
                }
            }
        }
        if masks.isEmpty {
            ui.label("A mask limits an adjustment to part of the picture:", column.row(18), weight: Theme.regular, Theme.textQuiet)
            ui.label("a face, the sky, or only the highlights.", column.row(18), weight: Theme.regular, Theme.textQuiet)
        } else {
            for mask in masks {
                let row = column.row()
                let id = "mask.\(mask.name)"
                let selected = mask.id == model.selectedMaskID
                let area = Box(x: row.x - Theme.x2, y: row.y, w: row.w + Theme.x4, h: row.h)
                let hot = ui.hot(id, area)
                if selected || hot {
                    window.fill(area, radius: Theme.radiusSurface, selected ? Theme.surface : Theme.hover)
                }
                ui.label(mask.name, Box(x: row.x, y: row.y, w: row.w - 100, h: row.h), mask.enabled ? Theme.textPrimary : Theme.textDisabled)
                // The row's buttons keep their place and only show when wanted, so nothing
                // moves. A mask that is switched off always shows it.
                let remove = Box(x: row.maxX - 52, y: row.y + 3, w: 52, h: row.h - 6)
                let onOff = Box(x: remove.x - 40, y: row.y + 3, w: 36, h: row.h - 6)
                var taken = false
                if selected || hot || !mask.enabled {
                    if ui.button(id + ".on", mask.enabled ? "On" : "Off", onOff, kind: .quiet, size: 11) {
                        model.updateMask(mask.id) { $0.enabled.toggle() }
                        taken = true
                    }
                }
                if selected || hot {
                    if ui.button(id + ".delete", "Delete", remove, kind: .quiet, size: 11) {
                        model.removeMask(mask.id)
                        taken = true
                    }
                }
                if !taken, ui.click(id, area) {
                    model.selectedMaskID = selected ? nil : mask.id
                }
            }
            let overlay = column.row()
            ui.label("Show the selected mask's area in red", overlay, Theme.textSecondary)
            if ui.toggle("masks.overlay", Box(x: overlay.maxX - 32, y: overlay.y, w: 32, h: overlay.h), isOn: model.showMaskOverlay) {
                model.showMaskOverlay.toggle()
            }
        }
        endSection(&column)

        guard let mask = model.selectedMask else {
            if !masks.isEmpty {
                column.y += Theme.x3
                ui.label("Select a mask to change it.", column.row(20), weight: Theme.regular, Theme.textQuiet)
            }
            return
        }
        let id = mask.id

        _ = heading(&column, "Area")
        let shapes: [MaskShape] = [.radial, .linear, .none]
        if let chosen = ui.segmented("mask.shape", ["Radial", "Linear", "Whole frame"], selected: shapes.firstIndex(of: mask.shape) ?? 0, column.row()) {
            model.updateMask(id) { $0.shape = shapes[chosen] }
        }
        column.y += Theme.x1
        // Settings that do not apply to the shape stay in place, unavailable.
        maskSlider(&column, mask, "mask.feather", "Feather", \.feather, range: 0...100, standard: 50, enabled: mask.shape == .radial)
        maskSwitch(&column, mask, "mask.invert", "Invert", \.invert, enabled: mask.shape != .none)
        endSection(&column)

        _ = heading(&column, "Brightness range")
        maskSwitch(&column, mask, "mask.luma", "Only where this bright", \.lumaEnabled)
        maskSlider(&column, mask, "mask.lumaLow", "From", \.lumaLow, range: 0...100, enabled: mask.lumaEnabled)
        maskSlider(&column, mask, "mask.lumaHigh", "To", \.lumaHigh, range: 0...100, standard: 100, enabled: mask.lumaEnabled)
        maskSlider(&column, mask, "mask.lumaSoftness", "Softness", \.lumaSoftness, range: 0...50, standard: 10, enabled: mask.lumaEnabled)
        endSection(&column)

        let adjusted = mask.exposure != 0 || mask.contrast != 0 || mask.saturation != 0
            || mask.temperature != 0 || mask.tint != 0 || mask.strength != 100
        if heading(&column, "Adjustment", reset: "mask.reset", modified: adjusted) {
            model.updateMask(id) { mask in
                mask.exposure = 0
                mask.contrast = 0
                mask.saturation = 0
                mask.temperature = 0
                mask.tint = 0
                mask.strength = 100
            }
        }
        maskSlider(&column, mask, "mask.exposure", "Exposure", \.exposure, range: -4...4, decimals: 2)
        maskSlider(&column, mask, "mask.contrast", "Contrast", \.contrast)
        maskSlider(&column, mask, "mask.saturation", "Saturation", \.saturation)
        maskSlider(&column, mask, "mask.temperature", "Temperature", \.temperature)
        maskSlider(&column, mask, "mask.tint", "Tint", \.tint)
        maskSlider(&column, mask, "mask.strength", "Strength", \.strength, range: 0...100, standard: 100)
        endSection(&column)
    }

    private func maskSlider(_ column: inout Column, _ mask: MaskLayer, _ id: String, _ title: String, _ path: WritableKeyPath<MaskLayer, Double>,
                            range: ClosedRange<Double> = -100...100, standard: Double = 0, decimals: Int = 0, enabled: Bool = true) {
        let moved = ui.sliderRow(id, title, column.row(), value: mask[keyPath: path], range: range, standard: standard, decimals: decimals,
                                 enabled: enabled)
        track(id) {
            if let moved {
                let step = pow(10, Double(decimals))
                model.updateMask(mask.id) { $0[keyPath: path] = (moved * step).rounded() / step }
            }
        }
    }

    private func maskSwitch(_ column: inout Column, _ mask: MaskLayer, _ id: String, _ title: String, _ path: WritableKeyPath<MaskLayer, Bool>,
                            enabled: Bool = true) {
        let row = column.row()
        ui.label(title, row, enabled ? Theme.textSecondary : Theme.textDisabled)
        if ui.toggle(id, Box(x: row.maxX - 32, y: row.y, w: 32, h: row.h), isOn: mask[keyPath: path], enabled: enabled) {
            model.updateMask(mask.id) { $0[keyPath: path].toggle() }
        }
    }
}
