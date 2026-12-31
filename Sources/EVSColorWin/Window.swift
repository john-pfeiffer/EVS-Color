import CEVSWin
import EVSColorCore
import EVSColorD3D
import Foundation

/// A colour as 0xRRGGBBAA.
typealias Paint = UInt32

/// A rectangle in the window, in points from its top left corner.
struct Box: Equatable {
    var x: Float
    var y: Float
    var w: Float
    var h: Float

    static let zero = Box(x: 0, y: 0, w: 0, h: 0)

    var maxX: Float { x + w }
    var maxY: Float { y + h }
    var midX: Float { x + w / 2 }
    var midY: Float { y + h / 2 }

    func contains(_ px: Float, _ py: Float) -> Bool {
        px >= x && px < maxX && py >= y && py < maxY
    }

    func inset(_ dx: Float, _ dy: Float) -> Box {
        Box(x: x + dx, y: y + dy, w: max(w - dx * 2, 0), h: max(h - dy * 2, 0))
    }
}

enum TextAlign {
    case left, center, right
}

/// One line of a menu.
struct MenuEntry {
    var title = ""
    var command = 0
    var isChecked = false
    var isDisabled = false
    var isSeparator = false
    var submenu: [MenuEntry]?

    static let separator = MenuEntry(isSeparator: true)

    static func item(_ title: String, _ command: Int, checked: Bool = false, disabled: Bool = false) -> MenuEntry {
        MenuEntry(title: title, command: command, isChecked: checked, isDisabled: disabled)
    }

    static func menu(_ title: String, _ entries: [MenuEntry]) -> MenuEntry {
        MenuEntry(title: title, submenu: entries)
    }
}

func wide(_ text: String) -> [UInt16] {
    Array(text.utf16) + [0]
}

/// The app's window: what happens in it, and drawing into it.
final class Window {
    let device: GPUDevice
    private let pointer: OpaquePointer
    /// Draws the window's contents. Called whenever Windows wants them anew.
    var onPaint: (() -> Void)?

    init(device: GPUDevice, title: String, width: Int, height: Int, minWidth: Int, minHeight: Int) throws {
        self.device = device
        var message = [CChar](repeating: 0, count: 512)
        guard let made = evs_window_create(device.pointer, wide(title), Int32(width), Int32(height), Int32(minWidth),
                                           Int32(minHeight), &message, Int32(message.count)) else {
            let reason = message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw RendererError.resource(reason.isEmpty ? "a window (they are part of Windows only)" : reason)
        }
        pointer = made
        evs_window_on_paint(made, { context in
            guard let context else { return }
            Unmanaged<Window>.fromOpaque(context).takeUnretainedValue().onPaint?()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        evs_window_destroy(pointer)
    }

    func show() {
        evs_window_show(pointer)
    }

    func setTitle(_ title: String) {
        evs_window_set_title(pointer, wide(title))
    }

    /// The size of what the app draws in, in points, and how many pixels a point is.
    var size: (width: Float, height: Float, scale: Float) {
        var w: Float = 0, h: Float = 0, s: Float = 1
        evs_window_size(pointer, &w, &h, &s)
        return (w, h, s)
    }

    func invalidate() {
        evs_window_invalidate(pointer)
    }

    /// Puts a wake event among the window's events. May be called from any thread.
    func wake() {
        evs_window_wake(pointer)
    }

    /// Where on the screen the top left corner of what the app draws in is, in pixels.
    var origin: (x: Int, y: Int) {
        var x: Int32 = 0, y: Int32 = 0
        evs_window_origin(pointer, &x, &y)
        return (Int(x), Int(y))
    }

    func setBusy(_ busy: Bool) {
        evs_window_set_busy(pointer, busy ? 1 : 0)
    }

    /// The window's icon, and the taskbar's, from a picture file.
    func setIcon(_ file: URL) {
        evs_window_set_icon(pointer, wide(file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path))
    }

    /// The whole screen without title or menu bar, or the window it was.
    func setFullScreen(_ fullScreen: Bool) {
        evs_window_set_fullscreen(pointer, fullScreen ? 1 : 0)
    }

    /// The next thing that happened, or nil once the app is to end. Without `wait`,
    /// an event of kind `EVSEventNone` when nothing has.
    func nextEvent(wait: Bool) -> EVSEvent? {
        var event = EVSEvent()
        return evs_window_next_event(pointer, &event, wait ? 1 : 0) != 0 ? event : nil
    }

    func setTimer(milliseconds: Int) {
        evs_window_set_timer(pointer, Int32(milliseconds))
    }

    func quit() {
        evs_window_quit(pointer)
    }

    func droppedFiles() -> [URL] {
        (0..<Int(evs_window_dropped_count(pointer))).compactMap { index in
            var path = [UInt16](repeating: 0, count: 4096)
            let length = Int(evs_window_dropped_file(pointer, Int32(index), &path, Int32(path.count)))
            return length > 0 ? URL(fileURLWithPath: String(decoding: path[0..<length], as: UTF16.self)) : nil
        }
    }

    // MARK: Drawing

    func begin(_ background: Paint) -> Bool {
        evs_draw_begin(pointer, background) != 0
    }

    /// Ends the frame. Without `present` it is not shown: for a frame that turned out
    /// to be out of date while it was drawn, and is drawn again at once.
    func end(present: Bool = true) {
        _ = evs_draw_end(pointer, present ? 1 : 0)
    }

    func fill(_ b: Box, radius: Float = 0, _ color: Paint) {
        evs_draw_rect(pointer, b.x, b.y, b.w, b.h, radius, color)
    }

    func frame(_ b: Box, radius: Float = 0, line: Float = 1, _ color: Paint) {
        evs_draw_frame(pointer, b.x, b.y, b.w, b.h, radius, line, color)
    }

    func line(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, width: Float = 1, _ color: Paint) {
        evs_draw_line(pointer, x0, y0, x1, y1, width, color)
    }

    func ellipse(_ x: Float, _ y: Float, radius: Float, _ color: Paint) {
        evs_draw_ellipse(pointer, x, y, radius, radius, color)
    }

    /// The shape between a row of points (x, y, x, y, …) and the line `base` below them.
    func area(_ points: [Float], base: Float, _ color: Paint, add: Bool = false) {
        evs_draw_area(pointer, points, Int32(points.count / 2), base, color, add ? 1 : 0)
    }

    func text(_ string: String, in b: Box, size: Float = 12, weight: Int = 400, align: TextAlign = .left, _ color: Paint) {
        guard !string.isEmpty, b.w > 0 else { return }
        let flags: Int32 = align == .center ? EVS_TEXT_CENTER : align == .right ? EVS_TEXT_RIGHT : 0
        evs_draw_text(pointer, wide(string), b.x, b.y, b.w, b.h, size, Int32(weight), flags, color)
    }

    func textWidth(_ string: String, size: Float = 12, weight: Int = 400) -> Float {
        evs_text_width(pointer, wide(string), size, Int32(weight))
    }

    func draw(_ texture: GPUTexture, in b: Box, radius: Float = 0, opacity: Float = 1) {
        evs_draw_texture(pointer, texture.pointer, b.x, b.y, b.w, b.h, radius, opacity)
    }

    /// What is drawn from here on shows inside the box only, until `popClip`.
    func pushClip(_ b: Box) {
        evs_draw_clip(pointer, b.x, b.y, b.w, b.h)
    }

    func popClip() {
        evs_draw_unclip(pointer)
    }

    // MARK: Menus

    private func build(_ entries: [MenuEntry], popup: Bool) -> OpaquePointer? {
        guard let menu = evs_menu_create(popup ? 1 : 0) else { return nil }
        for entry in entries {
            if entry.isSeparator {
                evs_menu_add_separator(menu)
            } else if let submenu = entry.submenu {
                evs_menu_add_submenu(menu, wide(entry.title), build(submenu, popup: true))
            } else {
                let flags = (entry.isChecked ? EVS_MENU_CHECKED : 0) | (entry.isDisabled ? EVS_MENU_DISABLED : 0)
                evs_menu_add(menu, Int32(entry.command), wide(entry.title), flags)
            }
        }
        return menu
    }

    func setMenuBar(_ menus: [MenuEntry]) {
        evs_window_set_menu(pointer, build(menus, popup: false))
    }

    /// Shows a menu and waits for a choice. The command chosen, or 0.
    func popup(_ entries: [MenuEntry], x: Float, y: Float) -> Int {
        Int(evs_menu_popup(pointer, build(entries, popup: true), x, y))
    }

    func setShortcuts(_ list: [(modifiers: Int32, key: Int, command: Int)]) {
        let shortcuts = list.map { EVSShortcut(modifiers: $0.modifiers, key: Int32($0.key), command: Int32($0.command)) }
        evs_window_set_shortcuts(pointer, shortcuts, Int32(shortcuts.count))
    }

    // MARK: Dialogs and the clipboard

    /// `kinds` names the files to show, as "Pictures|*.jpg;*.png|All files|*.*".
    func openFiles(title: String, kinds: String, many: Bool) -> [URL] {
        var paths = [UInt16](repeating: 0, count: 65536)
        let count = Int(evs_dialog_open(pointer, wide(title), wide(kinds), many ? 1 : 0, &paths, Int32(paths.count)))
        var urls: [URL] = []
        var start = 0
        while urls.count < count, let end = paths[start...].firstIndex(of: 0), end > start {
            urls.append(URL(fileURLWithPath: String(decoding: paths[start..<end], as: UTF16.self)))
            start = end + 1
        }
        return urls
    }

    /// Where to save, or nil. `kind` is which of the kinds was chosen, from 0.
    func saveFile(title: String, name: String, kinds: String, kind: inout Int) -> URL? {
        var path = [UInt16](repeating: 0, count: 4096)
        var chosen = Int32(kind)
        guard evs_dialog_save(pointer, wide(title), wide(name), wide(kinds), &chosen, &path, Int32(path.count)) != 0,
              let end = path.firstIndex(of: 0), end > 0 else { return nil }
        kind = Int(chosen)
        return URL(fileURLWithPath: String(decoding: path[0..<end], as: UTF16.self))
    }

    @discardableResult
    func message(title: String, text: String, warning: Bool = false, buttons: Int = 0) -> Bool {
        evs_dialog_message(pointer, wide(title), wide(text), warning ? 1 : 0, Int32(buttons)) != 0
    }

    var clipboard: String {
        get {
            var text = [UInt16](repeating: 0, count: 1 << 20)
            let length = Int(evs_clipboard_get(pointer, &text, Int32(text.count)))
            return String(decoding: text[0..<length], as: UTF16.self)
        }
        set {
            _ = evs_clipboard_set(pointer, wide(newValue))
        }
    }

    static func reveal(_ url: URL) {
        evs_shell_reveal(wide(url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path))
    }
}
