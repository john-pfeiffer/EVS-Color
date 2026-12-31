import Foundation

/// The controls of the interface. Each is one call that draws the control and says what
/// the pointer did to it, on every event anew: there is no tree of views to keep in
/// step with the app's state, the state is simply drawn.
final class UI {
    let window: Window

    // The pointer, as of the event being handled.
    var px: Float = -1
    var py: Float = -1
    var isDown = false
    /// The button went down, or came up, with this very event.
    var pressed = false
    var released = false
    var doubleClick = false
    /// The right button went down with this event.
    var rightPressed = false
    /// Notches the wheel turned with this event, up being positive.
    var wheel: Float = 0
    /// Shift and Ctrl as they were held at the last event of the pointer.
    var shift = false
    var control = false

    /// The control the pointer was pressed on, until the button is let go.
    private(set) var active: String?
    private var grabValue = 0.0
    private var grabX: Float = 0
    private var grabY: Float = 0
    private var grabPoint = (x: 0.0, y: 0.0)
    /// A drag on a value began or ended during this frame: one step for Undo.
    var dragBegan = false
    var dragEnded = false
    /// What to do once the frame is drawn: menus and dialogs, which wait for an answer.
    var later: [() -> Void] = []

    /// How far each scrolling area has been scrolled, by its name.
    private var scrolled: [String: Float] = [:]
    /// The areas controls are confined to; outside them the pointer is not theirs.
    private var confines: [Box] = []
    private var scrollBars: [Box?] = []
    /// While a panel is open over the window, the controls below it are only drawn.
    var isBlocked = false

    /// The text field that is being typed into, and what has been typed since it was
    /// last drawn.
    var focus: String?
    var typed = ""
    var backspaces = 0
    var enterPressed = false

    /// Where each control was drawn in this frame, by its name: for the check that
    /// works the app through its interface, which has to find them.
    var recordsMap = false
    private(set) var map: [(id: String, box: Box)] = []

    init(window: Window) {
        self.window = window
    }

    func beginFrame() {
        map.removeAll(keepingCapacity: true)
        confines.removeAll()
        scrollBars.removeAll()
    }

    /// To be called when the event has been handled and the frame drawn.
    func endEvent() {
        if released {
            active = nil
        }
        pressed = false
        released = false
        doubleClick = false
        rightPressed = false
        wheel = 0
        dragBegan = false
        dragEnded = false
        typed = ""
        backspaces = 0
        enterPressed = false
    }

    private func note(_ id: String, _ b: Box) {
        guard recordsMap else { return }
        // Only as much of it as can be seen and clicked.
        var seen = b
        for c in confines {
            let x0 = max(seen.x, c.x), y0 = max(seen.y, c.y)
            let x1 = min(seen.maxX, c.maxX), y1 = min(seen.maxY, c.maxY)
            seen = Box(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
        }
        if seen.w > 2, seen.h > 2 {
            map.append((id, seen))
        }
    }

    func isOver(_ b: Box) -> Bool {
        !isBlocked && b.contains(px, py) && confines.allSatisfy { $0.contains(px, py) }
    }

    /// The pointer is over the control and no other control holds it.
    /// Puts something that is no control on the map of the window, for whoever works the
    /// app from outside.
    func mark(_ id: String, _ b: Box) {
        note(id, b)
    }

    private func isHot(_ id: String, _ b: Box) -> Bool {
        isOver(b) && (active == nil || active == id)
    }

    /// True on the event with which the control was clicked: pressed and let go on it.
    private func clicked(_ id: String, _ b: Box, enabled: Bool) -> Bool {
        note(id, b)
        guard enabled else { return false }
        if pressed, isOver(b), active == nil {
            active = id
        }
        return released && active == id && isOver(b)
    }

    /// True on the event with which an area drawn by the caller was clicked.
    func click(_ id: String, _ b: Box, enabled: Bool = true) -> Bool {
        clicked(id, b, enabled: enabled)
    }

    /// The pointer is over an area drawn by the caller, and no other control holds it.
    func hot(_ id: String, _ b: Box) -> Bool {
        isHot(id, b)
    }

    /// Takes the press for an area that is no control of its own, such as the picture.
    /// True while the pointer is held down on it.
    func holds(_ id: String, _ b: Box) -> Bool {
        note(id, b)
        if pressed, isOver(b), active == nil {
            active = id
        }
        return active == id
    }

    // MARK: Text and buttons

    func label(_ text: String, _ b: Box, size: Float = 12, weight: Int = Theme.medium, align: TextAlign = .left,
               _ color: Paint = Theme.textSecondary) {
        window.text(text, in: b, size: size, weight: weight, align: align, color)
    }

    enum ButtonKind {
        case primary, secondary, quiet
    }

    @discardableResult
    func button(_ id: String, _ title: String, _ b: Box, kind: ButtonKind = .secondary, enabled: Bool = true,
                isOn: Bool = false, size: Float = 13) -> Bool {
        let hot = enabled && isHot(id, b)
        let held = hot && isDown && active == id
        switch kind {
        case .primary:
            window.fill(b, radius: Theme.radiusControl, !enabled ? Theme.surface : held ? Theme.activePressed : hot ? Theme.activeHover : Theme.active)
            window.text(title, in: b, size: size, weight: Theme.medium, align: .center, enabled ? Theme.onActive : Theme.textDisabled)
        case .secondary:
            window.fill(b, radius: Theme.radiusControl, held ? Theme.surfaceBright : hot ? Theme.surfaceRaised : Theme.surface)
            window.text(title, in: b, size: size, weight: Theme.medium, align: .center, enabled ? Theme.textPrimary : Theme.textDisabled)
        case .quiet:
            if isOn {
                window.fill(b, radius: Theme.radiusInner, Theme.surfaceRaised)
            } else if hot {
                window.fill(b, radius: Theme.radiusInner, held ? Theme.pressed : Theme.hover)
            }
            window.text(title, in: b, size: size, weight: Theme.medium, align: .center,
                        !enabled ? Theme.textDisabled : hot || isOn ? Theme.textPrimary : Theme.textTertiary)
        }
        return clicked(id, b, enabled: enabled)
    }

    /// A switch. True when it was clicked.
    func toggle(_ id: String, _ b: Box, isOn: Bool, enabled: Bool = true) -> Bool {
        let track = Box(x: b.midX - 14, y: b.midY - 8, w: 28, h: 16)
        let hot = enabled && isHot(id, b)
        window.fill(track, radius: 8, !enabled ? Theme.surface : isOn ? (hot ? Theme.activeHover : Theme.active) : hot ? Theme.surfaceBright : Theme.surfaceRaised)
        window.ellipse(isOn ? track.maxX - 8 : track.x + 8, track.midY, radius: 6,
                       !enabled ? Theme.textDisabled : isOn ? Theme.onActive : Theme.textSecondary)
        return clicked(id, b, enabled: enabled)
    }

    /// A button that opens a menu: its current choice with a chevron. True when clicked.
    func dropdown(_ id: String, _ title: String, _ b: Box, enabled: Bool = true) -> Bool {
        let hot = enabled && isHot(id, b)
        window.fill(b, radius: Theme.radiusControl, hot ? Theme.surfaceRaised : Theme.surface)
        window.text(title, in: Box(x: b.x + Theme.x2, y: b.y, w: b.w - Theme.x2 - 22, h: b.h), size: 12, weight: Theme.medium,
                    enabled ? Theme.textPrimary : Theme.textDisabled)
        chevron(b.maxX - 13, b.midY, enabled ? Theme.textTertiary : Theme.textDisabled)
        return clicked(id, b, enabled: enabled)
    }

    func chevron(_ cx: Float, _ cy: Float, _ color: Paint) {
        window.line(cx - 3.5, cy - 1.5, cx, cy + 2, width: 1.3, color)
        window.line(cx, cy + 2, cx + 3.5, cy - 1.5, width: 1.3, color)
    }

    /// A row of choices of which one is on. The one clicked, if any. Not enabled, it
    /// still shows what is in use.
    func segmented(_ id: String, _ titles: [String], selected: Int, _ b: Box, enabled: Bool = true) -> Int? {
        window.fill(b, radius: Theme.radiusControl, Theme.surface)
        let w = (b.w - 4) / Float(max(titles.count, 1))
        var chosen: Int?
        for (i, title) in titles.enumerated() {
            let cell = Box(x: b.x + 2 + Float(i) * w, y: b.y + 2, w: w, h: b.h - 4)
            let name = "\(id).\(title)"
            let hot = enabled && isHot(name, cell)
            if i == selected {
                window.fill(cell, radius: Theme.radiusInner, enabled ? Theme.active : Theme.surfaceBright)
            } else if hot {
                window.fill(cell, radius: Theme.radiusInner, Theme.hover)
            }
            window.text(title, in: cell, size: 12, weight: Theme.medium, align: .center,
                        !enabled ? Theme.textDisabled : i == selected ? Theme.onActive : Theme.textSecondary)
            if clicked(name, cell, enabled: enabled), i != selected {
                chosen = i
            }
        }
        return chosen
    }

    // MARK: Sliders

    /// A slider on a line. Returns the value it was dragged to. A double click puts it
    /// back to `standard`, from where the line is filled.
    func slider(_ id: String, _ b: Box, value: Double, range: ClosedRange<Double>, standard: Double, enabled: Bool = true,
                resets: Bool = true) -> Double? {
        note(id, b)
        let knob: Float = 6
        let left = b.x + knob, right = b.maxX - knob
        let span = Double(max(right - left, 1))
        let extent = range.upperBound - range.lowerBound
        func position(_ v: Double) -> Float {
            left + Float((min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / extent * span)
        }
        let hot = enabled && isHot(id, b)
        var result: Double?
        if enabled, pressed, isOver(b), active == nil {
            active = id
            dragBegan = true
            if doubleClick, resets {
                result = standard
            } else {
                // Taking hold of the knob keeps it where it is under the pointer; a
                // click on the line brings it there.
                let at = position(value)
                grabValue = abs(px - at) <= knob + 2 ? value
                    : range.lowerBound + Double(min(max(px, left), right) - left) / span * extent
                grabX = px
                if grabValue != value {
                    result = grabValue
                }
            }
        } else if active == id, isDown, !(doubleClick && resets) {
            let v = min(max(grabValue + Double(px - grabX) / span * extent, range.lowerBound), range.upperBound)
            if v != value {
                result = v
            }
        }
        if active == id, released {
            dragEnded = true
        }
        let shown = result ?? value
        let cy = b.midY
        window.fill(Box(x: left, y: cy - 1, w: right - left, h: 2), radius: 1, enabled ? Theme.surfaceRaised : Theme.surface)
        let from = position(standard), to = position(shown)
        if enabled, abs(to - from) > 0.5 {
            window.fill(Box(x: min(from, to), y: cy - 1, w: abs(to - from), h: 2), radius: 1, Theme.active)
        }
        window.ellipse(to, cy, radius: active == id ? knob : hot ? knob - 0.5 : knob - 1, enabled ? Theme.active : Theme.textDisabled)
        return result
    }

    static func number(_ value: Double, decimals: Int) -> String {
        let text = String(format: "%.\(decimals)f", value)
        // No "-0".
        return Double(text) == 0 ? String(format: "%.\(decimals)f", 0.0) : text
    }

    /// A row of the inspector with a name, a slider and its value.
    func sliderRow(_ id: String, _ title: String, _ b: Box, value: Double, range: ClosedRange<Double> = -100...100,
                   standard: Double = 0, decimals: Int = 0, enabled: Bool = true) -> Double? {
        label(title, Box(x: b.x, y: b.y, w: Theme.rowLabel, h: b.h), enabled ? Theme.textSecondary : Theme.textDisabled)
        let track = Box(x: b.x + Theme.rowLabel + Theme.x2, y: b.y, w: b.w - Theme.rowLabel - Theme.rowValue - Theme.x2 * 2, h: b.h)
        let result = slider(id, track, value: value, range: range, standard: standard, enabled: enabled)
        label(UI.number(result ?? value, decimals: decimals), Box(x: b.maxX - Theme.rowValue, y: b.y, w: Theme.rowValue, h: b.h),
              weight: Theme.regular, align: .right, enabled ? Theme.textTertiary : Theme.textDisabled)
        return result
    }

    /// A disc to push a colour into: its middle is none. `x` runs to the right and `y`
    /// upwards, each from −1 to 1. Returns where the puck was dragged to. It moves half
    /// as far as the pointer, which makes small corrections easy to place; a double
    /// click puts it back in the middle.
    func wheel(_ id: String, _ b: Box, x: Double, y: Double, enabled: Bool = true) -> (x: Double, y: Double)? {
        note(id, b)
        let radius = min(b.w, b.h) / 2
        let cx = b.midX, cy = b.midY
        var result: (x: Double, y: Double)?
        if enabled, pressed, isOver(b), active == nil {
            active = id
            dragBegan = true
            grabX = px
            grabY = py
            grabPoint = (x, y)
            if doubleClick {
                result = (0, 0)
            }
        } else if active == id, isDown, !doubleClick {
            var nx = grabPoint.x + Double((px - grabX) / radius) * 0.5
            var ny = grabPoint.y - Double((py - grabY) / radius) * 0.5
            let length = (nx * nx + ny * ny).squareRoot()
            if length > 1 {
                nx /= length
                ny /= length
            }
            if nx != x || ny != y {
                result = (nx, ny)
            }
        }
        if active == id, released {
            dragEnded = true
        }
        // The colours towards the rim; the middle, where the puck rests, is neutral.
        let steps = 60
        for i in 0..<steps {
            let a0 = Float(i) / Float(steps) * 2 * .pi, a1 = Float(i + 1) / Float(steps) * 2 * .pi + 0.02
            let r = radius - 2.5
            window.line(cx + cos(a0) * r, cy - sin(a0) * r, cx + cos(a1) * r, cy - sin(a1) * r, width: 5,
                        UI.hue(Double(i) / Double(steps), enabled ? 0.8 : 0.15))
        }
        window.ellipse(cx, cy, radius: radius - 5, Theme.surface)
        window.ellipse(cx, cy, radius: 1.5, Theme.textDisabled)
        let shown = result ?? (x, y)
        let kx = cx + Float(shown.x) * radius, ky = cy - Float(shown.y) * radius
        if enabled, active == id || isHot(id, b) {
            window.ellipse(kx, ky, radius: 10, active == id ? 0xFFFFFF2E : 0xFFFFFF1A)
        }
        window.ellipse(kx, ky + 0.5, radius: 5.5, 0x00000066)
        window.ellipse(kx, ky, radius: 5, enabled ? Theme.active : Theme.textDisabled)
        return result
    }

    /// A colour of the wheel: a turn of 0 is red, going by way of yellow and green.
    static func hue(_ turn: Double, _ strength: Double = 1, saturation: Double = 0.85, brightness: Double = 0.9) -> Paint {
        let h = (turn.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let rgb: (Double, Double, Double)
        switch Int(h) {
        case 0: rgb = (1, x, 0)
        case 1: rgb = (x, 1, 0)
        case 2: rgb = (0, 1, x)
        case 3: rgb = (0, x, 1)
        case 4: rgb = (x, 0, 1)
        default: rgb = (1, 0, x)
        }
        func part(_ v: Double) -> UInt32 {
            UInt32(min(max((1 - saturation + saturation * v) * brightness, 0), 1) * 255 + 0.5)
        }
        return part(rgb.0) << 24 | part(rgb.1) << 16 | part(rgb.2) << 8 | UInt32(min(max(strength, 0), 1) * 255 + 0.5)
    }

    // MARK: Typing

    /// A line of text to type into. True when Enter was pressed in it.
    func textField(_ id: String, _ b: Box, text: inout String, placeholder: String = "") -> Bool {
        if clicked(id, b, enabled: true) {
            focus = id
        }
        var entered = false
        if focus == id {
            if backspaces > 0 {
                text.removeLast(min(backspaces, text.count))
            }
            text += typed
            entered = enterPressed
        }
        window.fill(b, radius: Theme.radiusControl, Theme.canvas)
        window.frame(b, radius: Theme.radiusControl, line: 1, focus == id ? Theme.textTertiary : Theme.ringStrong)
        let inner = Box(x: b.x + Theme.x2, y: b.y, w: b.w - Theme.x2 * 2, h: b.h)
        if text.isEmpty {
            window.text(placeholder, in: inner, size: 13, weight: Theme.regular, Theme.textDisabled)
        } else {
            window.text(text, in: inner, size: 13, weight: Theme.regular, Theme.textPrimary)
        }
        if focus == id {
            let at = min(inner.x + window.textWidth(text, size: 13, weight: Theme.regular) + 1, inner.maxX)
            window.line(at, b.y + 6, at, b.maxY - 6, width: 1, Theme.textPrimary)
        }
        return entered
    }

    // MARK: Scrolling

    /// Starts an area that scrolls. Returns how far it is scrolled: what is drawn in it
    /// goes that much further up. `content` is the height of what it holds.
    func beginScroll(_ id: String, _ b: Box, content: Float) -> Float {
        let most = max(content - b.h, 0)
        var offset = min(max(scrolled[id] ?? 0, 0), most)
        if wheel != 0, isOver(b) {
            offset = min(max(offset - wheel * 48, 0), most)
            wheel = 0
        }
        scrolled[id] = offset
        confines.append(b)
        window.pushClip(b)
        // A thin bar says where in the whole this is. It is drawn last, over the content.
        var bar: Box?
        if most > 0 {
            let length = max(b.h * b.h / content, 24)
            bar = Box(x: b.maxX - 5, y: b.y + (b.h - length) * offset / most, w: 3, h: length)
        }
        scrollBars.append(bar)
        return offset
    }

    func endScroll() {
        if let bar = scrollBars.popLast() ?? nil {
            window.fill(bar, radius: 1.5, Theme.surfaceBright)
        }
        window.popClip()
        confines.removeLast()
    }

    /// Scrolls an area so that it starts at its top again.
    func resetScroll(_ id: String) {
        scrolled[id] = 0
    }

    func scroll(_ id: String, by amount: Float) {
        scrolled[id] = (scrolled[id] ?? 0) + amount
    }
}
