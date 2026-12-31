import CEVSWin
import EVSColorCore
import EVSColorD3D
import EVSMedia
import Foundation

/// What the menus and shortcuts ask for.
enum Command: Int {
    case open = 1, importLUT, export, exit
    case undo, redo
    case copyGrade, pasteAll, pasteGrade, pasteEffects, pasteMasks, resetGrade, selectAll, savePreset, showOriginal
    case zoomFit, zoomActual, zoomIn, zoomOut
    case showLUTFolder
    case focusMode
    case playPause, previousFrame, nextFrame, goToStart, speedStart, speedEnd

    /// Presets in a menu are numbered from here on.
    static let presetBase = 1000
}

/// The window and all that happens in it.
final class App {
    let window: Window
    let ui: UI
    let model: Model
    let viewer: Viewer

    private enum Panel {
        case export, presetName
    }

    private var panel: Panel?
    private var presetName = ""
    var inspectorTab = 0
    private var isDrawing = false
    private var frames = 0
    private var lastPan: (x: Float, y: Float) = (0, 0)
    private var menuSignature = ""
    /// The key that is showing the original while it is held.
    private var lastKey = 0
    private var originalKey: Int?
    private var stripScroll: Float = 0
    var gradeHeight: Float = 0
    var effectsHeight: Float = 0
    var masksHeight: Float = 0
    /// Only the picture is on screen, which is all of the screen. The panels come in
    /// from the right and the bottom edge while the pointer is there.
    var focus = false
    private var inspectorRevealed = false
    private var stripRevealed = false
    private var focusHints = 0
    var isInspectorInView: Bool { !focus || inspectorRevealed }
    /// The handle on the picture that is under the pointer, and the one being dragged.
    var hoveredHandle: PictureHandle?
    var draggedHandle: PictureHandle?
    /// How far from the handle's middle it was taken hold of.
    var handleGrab: (Float, Float) = (0, 0)
    /// The effects whose settings are shown, by name.
    var openEffects: Set<String> = []
    private var timerRuns = false

    /// Where to write, after every frame, where each control is: see `UI.map`.
    var mapPath: String?
    /// Where to write what happens, for a check to read.
    var logPath: String?
    /// Problems go to the log instead of into a dialog that waits for an answer.
    var quiet = false

    static let inspectorWidth = Theme.inspectorWidth
    static let stripHeight: Float = 100
    static let thumbnail = (w: Float(96), h: Float(54))

    init(device: GPUDevice, library: Library) throws {
        model = try Model(device: device, library: library)
        window = try Window(device: device, title: "EVS Color", width: 1280, height: 800, minWidth: 900, minHeight: 600)
        // The icon lies beside the program, where the package puts it.
        if let program = Bundle.main.executableURL {
            let icon = program.deletingLastPathComponent().appendingPathComponent("Icon.png")
            if FileManager.default.fileExists(atPath: icon.path) {
                window.setIcon(icon)
            }
        }
        ui = UI(window: window)
        viewer = Viewer(model: model)
        model.wake = { [window] in window.wake() }
        window.onPaint = { [weak self] in self?.frame() }
    }

    func log(_ line: String) {
        guard let logPath else { return }
        let text = line + "\n"
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            handle.closeFile()
        } else {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: logPath))
        }
    }

    // MARK: - The loop

    func run(opening files: [URL]) {
        ui.recordsMap = mapPath != nil
        window.setShortcuts(App.shortcuts)
        updateMenu()
        window.show()
        log("device: \(model.device.name)\(model.device.isSoftware ? " (software)" : "")")
        if files.isEmpty {
            model.restoreSession()
        } else {
            model.addFiles(files)
        }
        afterEvent()
        while let event = window.nextEvent(wait: true) {
            handle(event)
            afterEvent()
        }
        model.saveNow()
    }

    /// Draws the window after something happened, and does what the frame put off.
    private func afterEvent() {
        frame()
        ui.endEvent()
        let later = ui.later
        ui.later = []
        for action in later {
            action()
        }
        if let problem = model.problem {
            model.problem = nil
            log("problem: \(problem.title): \(problem.text)")
            if !quiet {
                window.message(title: problem.title, text: problem.text, warning: true)
            }
        }
        if !later.isEmpty {
            frame()
        }
        if let note = model.takeExportNote() {
            log(note)
        }
        updateMenu()
        // Small pictures for the list, one between any two other things.
        if model.items.contains(where: { !$0.thumbnailTried }) {
            window.wake()
        }
        let wantsTimer = model.toast != nil || model.hasUnsavedChanges
        if wantsTimer != timerRuns {
            timerRuns = wantsTimer
            window.setTimer(milliseconds: wantsTimer ? 250 : 0)
        }
    }

    private func handle(_ event: EVSEvent) {
        switch event.kind {
        case EVSEventClose:
            model.endExportNow()
            model.saveNow()
            window.quit()
        case EVSEventMouseMove:
            pointer(event)
        case EVSEventMouseDown:
            pointer(event)
            if event.button == 0 {
                ui.isDown = true
                ui.pressed = true
                ui.doubleClick = event.clicks == 2
                // A click anywhere else ends typing.
                if panel == nil {
                    ui.focus = nil
                }
            } else if event.button == 1 {
                ui.rightPressed = true
            }
        case EVSEventMouseUp:
            pointer(event)
            if event.button == 0 {
                ui.isDown = false
                ui.released = true
            }
        case EVSEventMouseWheel:
            pointer(event)
            ui.wheel = event.delta
        case EVSEventMouseLeave:
            ui.px = -1
            ui.py = -1
        case EVSEventKeyDown:
            keyDown(Int(event.code), modifiers: event.modifiers, repeats: event.clicks != 0)
        case EVSEventKeyUp:
            if originalKey == Int(event.code) {
                originalKey = nil
                model.showOriginal = false
            }
        case EVSEventCharacter:
            guard let scalar = Unicode.Scalar(UInt32(event.code)) else { break }
            if ui.focus != nil {
                ui.typed.append(Character(scalar))
            } else if scalar == "\\", !isModal, model.selectedItem != nil, originalKey == nil {
                // Held, it shows the file before grading.
                originalKey = lastKey
                model.showOriginal = true
            }
        case EVSEventCommand:
            perform(Int(event.code))
        case EVSEventDropFiles:
            model.addFiles(window.droppedFiles())
        case EVSEventTimer:
            model.saveIfDue()
            if let toast = model.toast, toast.until <= Date() {
                model.dismissToast()
            }
        case EVSEventWake:
            model.collect()
            _ = model.makeNextThumbnail()
        default:
            break
        }
    }

    private func pointer(_ event: EVSEvent) {
        ui.px = event.x
        ui.py = event.y
        ui.shift = event.modifiers & EVS_MODIFIER_SHIFT != 0
        ui.control = event.modifiers & EVS_MODIFIER_CONTROL != 0
    }

    private func keyDown(_ code: Int, modifiers: Int32, repeats: Bool) {
        lastKey = code
        let control = modifiers & EVS_MODIFIER_CONTROL != 0
        if ui.focus != nil {
            switch code {
            case 8: ui.backspaces += 1
            case 13: ui.enterPressed = true
            case 27: closePanel()
            case 0x56 where control: ui.typed += window.clipboard.filter { !$0.isNewline }
            default: break
            }
            return
        }
        if model.exportJob != nil {
            // While a movie is written, Escape asks to stop it and nothing else is taken.
            if code == 27, !repeats {
                model.cancelExport()
            }
            return
        }
        let plain = modifiers & (EVS_MODIFIER_CONTROL | EVS_MODIFIER_ALT) == 0
        let isVideo = model.selectedIsVideo
        switch code {
        case 27 where panel == nil && focus:
            // Escape leaves focus mode, as it leaves a full-screen video anywhere else.
            if !repeats {
                setFocus(false)
            }
        case 27:
            closePanel()
        case 13 where panel == .export:
            ui.enterPressed = true
        case 0x20 where panel == nil && isVideo && plain:
            if !repeats {
                model.togglePlay()
            }
        // The arrows step through a clip frame by frame, and through photos file by file.
        case 37 where panel == nil && plain:
            if isVideo {
                model.stepFrame(-1)
            } else {
                model.step(-1)
            }
        case 39 where panel == nil && plain:
            if isVideo {
                model.stepFrame(1)
            } else {
                model.step(1)
            }
        case 36 where panel == nil && isVideo && plain:
            model.seek(to: 0)
        case 33 where panel == nil:
            model.step(-1)
        case 34 where panel == nil:
            model.step(1)
        // In and out, as in every editor: the ends of the stretch that changes speed.
        case 0x49 where panel == nil && isVideo && plain:
            if !repeats {
                model.setSpeedMarker(.start)
            }
        case 0x4F where panel == nil && isVideo && plain:
            if !repeats {
                model.setSpeedMarker(.end)
            }
        default:
            break
        }
    }

    /// Something lies over the window that has to be dealt with first.
    private var isModal: Bool {
        panel != nil || model.exportJob != nil
    }

    private func closePanel() {
        panel = nil
        ui.focus = nil
    }

    private func setFocus(_ on: Bool) {
        guard on != focus else { return }
        focus = on
        inspectorRevealed = false
        stripRevealed = false
        viewer.fillsView = on
        window.setFullScreen(on)
        if on, focusHints < 2 {
            // The first times, says where the controls have gone.
            focusHints += 1
            model.showToast(Toast(text: "Controls are at the right and bottom edges. Esc leaves.", actionTitle: nil, action: nil, until: Date()),
                            for: 6)
        }
    }

    // MARK: - Commands

    static let shortcuts: [(modifiers: Int32, key: Int, command: Int)] = {
        let control = EVS_MODIFIER_CONTROL, shift = EVS_MODIFIER_SHIFT
        func key(_ character: Character) -> Int { Int(character.asciiValue ?? 0) }
        return [
            (control, key("O"), Command.open.rawValue),
            (control | shift, key("L"), Command.importLUT.rawValue),
            (control, key("E"), Command.export.rawValue),
            (control, key("Z"), Command.undo.rawValue),
            (control, key("Y"), Command.redo.rawValue),
            (control | shift, key("Z"), Command.redo.rawValue),
            (control | shift, key("C"), Command.copyGrade.rawValue),
            (control | shift, key("V"), Command.pasteAll.rawValue),
            (control | shift, key("R"), Command.resetGrade.rawValue),
            (control | shift, key("A"), Command.selectAll.rawValue),
            (control, key("B"), Command.showOriginal.rawValue),
            (control, key("0"), Command.zoomFit.rawValue),
            (control, key("1"), Command.zoomActual.rawValue),
            (control, 0xBB, Command.zoomIn.rawValue),
            (control, 0xBD, Command.zoomOut.rawValue),
            (0, 0x7A, Command.focusMode.rawValue),
        ]
    }()

    private func menus() -> [MenuEntry] {
        let has = model.selectedItem != nil
        let pastes = has && model.hasClipboard
        let count = model.selection.count
        let onto = count > 1 ? " onto \(count) Files" : ""
        let video = model.selectedIsVideo && model.player != nil
        var apply = model.presets.enumerated().map { MenuEntry.item($1.name, Command.presetBase + $0, disabled: !has) }
        if apply.isEmpty {
            apply = [.item("No Presets Yet", 0, disabled: true)]
        }
        return [
            .menu("&File", [
                .item("&Open…\tCtrl+O", Command.open.rawValue),
                .item("Import &LUT…\tCtrl+Shift+L", Command.importLUT.rawValue),
                .item("Show LUT &Folder", Command.showLUTFolder.rawValue),
                .separator,
                .item("&Export…\tCtrl+E", Command.export.rawValue, disabled: !model.canExport),
                .separator,
                .item("E&xit", Command.exit.rawValue),
            ]),
            .menu("&Edit", [
                .item("&Undo\tCtrl+Z", Command.undo.rawValue, disabled: !model.canUndo),
                .item("&Redo\tCtrl+Y", Command.redo.rawValue, disabled: !model.canRedo),
            ]),
            .menu("&Grade", [
                .item("&Copy Grade\tCtrl+Shift+C", Command.copyGrade.rawValue, disabled: !has),
                .item("&Paste All\(onto)\tCtrl+Shift+V", Command.pasteAll.rawValue, disabled: !pastes),
                .item("Paste &Grade Only\(onto)", Command.pasteGrade.rawValue, disabled: !pastes),
                .item("Paste &Effects Only\(onto)", Command.pasteEffects.rawValue, disabled: !pastes),
                .item("Paste &Masks Only\(onto)", Command.pasteMasks.rawValue, disabled: !pastes),
                .separator,
                .item("&Reset Grade\tCtrl+Shift+R", Command.resetGrade.rawValue, disabled: !has),
                .separator,
                .item("Select &All Files\tCtrl+Shift+A", Command.selectAll.rawValue, disabled: !has),
                .separator,
                .item("&Save as Preset…", Command.savePreset.rawValue, disabled: !has),
                .menu("Apply Prese&t", apply),
                .separator,
                .item("Show &Original\tCtrl+B", Command.showOriginal.rawValue, checked: model.showOriginal, disabled: !has),
            ]),
            .menu("&Playback", [
                .item((model.player?.isPlaying ?? false) ? "&Pause\tSpace" : "&Play\tSpace", Command.playPause.rawValue, disabled: !video),
                .item("&Next Frame\tRight", Command.nextFrame.rawValue, disabled: !video),
                .item("P&revious Frame\tLeft", Command.previousFrame.rawValue, disabled: !video),
                .item("&Go to Start\tHome", Command.goToStart.rawValue, disabled: !video),
                .separator,
                .item("Speed Ramp &Starts Here\tI", Command.speedStart.rawValue, disabled: !video),
                .item("Speed Ramp &Ends Here\tO", Command.speedEnd.rawValue, disabled: !video),
            ]),
            .menu("&View", [
                .item("Zoom to &Fit\tCtrl+0", Command.zoomFit.rawValue, disabled: !viewer.hasImage),
                .item("&Actual Size\tCtrl+1", Command.zoomActual.rawValue, disabled: !viewer.hasImage),
                .item("Zoom &In\tCtrl+=", Command.zoomIn.rawValue, disabled: !viewer.hasImage),
                .item("Zoom &Out\tCtrl+-", Command.zoomOut.rawValue, disabled: !viewer.hasImage),
                .separator,
                .item("Focus &Mode\tF11", Command.focusMode.rawValue, checked: focus),
            ]),
        ]
    }

    /// Gives the window its menu bar anew when what it says has changed.
    private func updateMenu() {
        let signature = [
            model.selectedItem != nil, model.hasClipboard, model.canUndo, model.canRedo, model.canExport, model.showOriginal, viewer.hasImage,
            focus, model.selectedIsVideo && model.player != nil, model.player?.isPlaying ?? false,
        ].map { $0 ? "1" : "0" }.joined() + "\(model.selection.count)" + model.presets.map(\.name).joined(separator: "\u{1}")
        guard signature != menuSignature else { return }
        menuSignature = signature
        window.setMenuBar(menus())
    }

    private func perform(_ code: Int) {
        if code >= Command.presetBase {
            let index = code - Command.presetBase
            if index < model.presets.count, panel == nil {
                model.applyPreset(model.presets[index])
            }
            return
        }
        guard let command = Command(rawValue: code) else { return }
        // While a panel is open only it is worked with.
        guard !isModal || command == .exit else { return }
        switch command {
        case .open: openFiles()
        case .importLUT: importLUTs()
        case .export:
            if model.canExport {
                panel = .export
            }
        case .exit:
            model.endExportNow()
            model.saveNow()
            window.quit()
        case .playPause: model.togglePlay()
        case .previousFrame: model.stepFrame(-1)
        case .nextFrame: model.stepFrame(1)
        case .goToStart: model.seek(to: 0)
        case .speedStart: model.setSpeedMarker(.start)
        case .speedEnd: model.setSpeedMarker(.end)
        case .undo: model.undo()
        case .redo: model.redo()
        case .copyGrade: model.copyGrade()
        case .pasteAll: model.paste(.all)
        case .pasteGrade: model.paste(.grade)
        case .pasteEffects: model.paste(.effects)
        case .pasteMasks: model.paste(.masks)
        case .resetGrade: model.resetGrade()
        case .selectAll: model.selectAll()
        case .savePreset:
            if model.selectedItem != nil {
                presetName = ""
                panel = .presetName
                ui.focus = "preset.name"
            }
        case .showOriginal:
            if model.selectedItem != nil {
                model.showOriginal.toggle()
            }
        case .zoomFit: viewer.zoomToFit()
        case .zoomActual: viewer.zoomToActualSize()
        case .zoomIn: viewer.zoom(by: 1.25)
        case .zoomOut: viewer.zoom(by: 0.8)
        case .focusMode: setFocus(!focus)
        case .showLUTFolder: Window.reveal(model.library.lutFolder)
        }
    }

    private func openFiles() {
        let photos = "*.jpg;*.jpeg;*.png;*.tif;*.tiff;*.bmp;*.heic;*.webp;*.nef"
        let videos = Model.videoExtensions.sorted().map { "*.\($0)" }.joined(separator: ";")
        let kinds = Media.isAvailable
            ? "Photos, videos and LUTs|\(photos);\(videos);*.cube|Photos|\(photos)|Videos|\(videos)|All files|*.*"
            : "Photos and LUTs|\(photos);*.cube|All files|*.*"
        let urls = window.openFiles(title: "Open", kinds: kinds, many: true)
        if !urls.isEmpty {
            model.addFiles(urls)
        }
    }

    @discardableResult
    func importLUTs() -> [String] {
        let urls = window.openFiles(title: "Import LUT", kinds: "LUTs|*.cube", many: true)
        return urls.isEmpty ? [] : model.importLUTs(urls)
    }

    /// Asks where the clip on show is to be written, and starts writing it.
    private func runVideoExport() {
        var options = model.videoExport
        options.codec = model.exportCodec
        let containers: [VideoExportOptions.Container] = options.codec == .proRes422HQ ? [.mov] : VideoExportOptions.Container.allCases
        var kind = containers.firstIndex(of: options.effectiveContainer) ?? 0
        let kinds = containers.map { "\($0 == .mov ? "QuickTime movie" : "MPEG-4 movie")|*.\($0.fileExtension)" }.joined(separator: "|")
        guard let chosen = window.saveFile(title: "Export", name: model.exportName, kinds: kinds, kind: &kind) else { return }
        if kind < containers.count, options.codec != .proRes422HQ {
            model.videoExport.container = containers[kind]
            options.container = containers[kind]
        }
        // Of the codec that is written, which is another where this PC lacks the one chosen.
        let ending = options.effectiveContainer.fileExtension
        var destination = chosen
        if destination.pathExtension.lowercased() != ending {
            destination = destination.appendingPathExtension(ending)
        }
        panel = nil
        model.exportVideo(to: destination)
    }

    private func runExport() {
        if model.selectedIsVideo {
            runVideoExport()
            return
        }
        let formats = PhotoFormat.writable
        var kind = formats.firstIndex(of: model.photoFormat) ?? 0
        let kinds = formats.map { "\($0.displayName)|*.\($0.fileExtension)" }.joined(separator: "|")
        guard let chosen = window.saveFile(title: "Export", name: model.exportName, kinds: kinds, kind: &kind) else { return }
        if kind < formats.count {
            model.photoFormat = formats[kind]
        }
        // The name as typed, with the ending of the kind chosen.
        var destination = chosen
        if destination.pathExtension.lowercased() != model.photoFormat.fileExtension {
            destination = destination.appendingPathExtension(model.photoFormat.fileExtension)
        }
        window.setBusy(true)
        let start = Date()
        model.export(to: destination)
        window.setBusy(false)
        log("export: \(destination.lastPathComponent) in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        panel = nil
    }

    // MARK: - Drawing

    private func frame() {
        guard !isDrawing else { return }
        isDrawing = true
        defer { isDrawing = false }
        // A second pass is drawn as if nothing had been let go, but the event still ends
        // as one in which it was: the control that was held is let go of.
        let wasReleased = ui.released
        defer { ui.released = wasReleased }
        let size = window.size
        guard size.width > 1, size.height > 1 else { return }
        let scale = size.scale
        let inspector = Box(x: size.width - App.inspectorWidth, y: 0, w: App.inspectorWidth, h: size.height)
        if focus {
            // A panel comes in when the pointer reaches its edge, and stays for as long
            // as the pointer is on it or holds one of its controls.
            let held = ui.active != nil
            if !held, ui.px >= size.width - 3 {
                inspectorRevealed = true
            } else if !held, !inspector.contains(ui.px, ui.py) {
                inspectorRevealed = false
            }
            let width = inspectorRevealed ? inspector.x : size.width
            let height = App.stripHeight + (model.selectedIsVideo ? Theme.bar : 0)
            let area = Box(x: 0, y: size.height - height, w: width, h: height)
            if !held, ui.py >= size.height - 3, ui.px < width {
                stripRevealed = true
            } else if !held, !area.contains(ui.px, ui.py) {
                stripRevealed = false
            }
        }
        let inspectorShown = !focus || inspectorRevealed, stripShown = !focus || stripRevealed
        let bar = Box(x: 0, y: 0, w: inspector.x, h: Theme.bar)
        let strip = Box(x: 0, y: size.height - App.stripHeight, w: inspectorShown ? inspector.x : size.width, h: App.stripHeight)
        // A clip has its controls between the picture and the list of files.
        let hasTransport = model.selectedIsVideo && model.player != nil
        let transport = Box(x: 0, y: strip.y - Theme.bar, w: strip.w, h: hasTransport ? Theme.bar : 0)
        let bottom = hasTransport ? transport.y : strip.y
        let view = focus ? Box(x: 0, y: 0, w: size.width, h: size.height)
            : Box(x: 0, y: bar.maxY, w: inspector.x, h: max(bottom - bar.maxY, 1))
        // In focus mode the panels lie over the picture, and what is under them is theirs.
        let covered = focus && ((inspectorShown && inspector.contains(ui.px, ui.py))
            || (stripShown && Box(x: strip.x, y: bottom, w: strip.w, h: size.height - bottom).contains(ui.px, ui.py)))
        // While a mask is worked on the picture keeps still, whatever shakes it.
        viewer.holdsStill = editableMask != nil

        // A frame that changes the picture is drawn a second time with the new picture
        // and only then shown, so that the picture never lags behind the controls.
        for pass in 0..<2 {
            ui.beginFrame()
            ui.isBlocked = isModal
            let toast = toastBox(in: view)
            if !covered {
                if !(toast?.contains(ui.px, ui.py) ?? false) {
                    handleInput(view, scale: scale)
                }
                viewerInput(view, scale: scale, avoiding: toast)
            }
            // The picture first: Direct3D draws it before Direct2D begins.
            let texture = viewer.texture(pixelWidth: Int((view.w * scale).rounded()), pixelHeight: Int((view.h * scale).rounded()),
                                         overlayMask: overlayMask)
            let version = model.pictureVersion
            guard window.begin(Theme.background) else { return }
            drawViewer(view, texture: texture)
            if texture != nil {
                drawHandles(view, scale: scale)
            }
            if !focus {
                drawBar(bar)
            }
            if stripShown {
                if hasTransport {
                    drawTransport(transport)
                }
                drawStrip(strip)
            }
            if inspectorShown {
                drawInspector(inspector)
            }
            drawToast(toast)
            ui.isBlocked = false
            drawPanel(size: size)
            let stale = pass == 0 && model.pictureVersion != version
            window.end(present: !stale)
            if !stale {
                break
            }
            // The second time nothing is pressed or let go anew.
            ui.pressed = false
            ui.released = false
            ui.doubleClick = false
            ui.rightPressed = false
            ui.wheel = 0
        }
        frames += 1
        writeMap(scale: scale)
    }

    // MARK: The picture

    private func viewerInput(_ box: Box, scale: Float, avoiding: Box?) {
        guard viewer.hasImage else { return }
        if let avoiding, avoiding.contains(ui.px, ui.py), ui.pressed {
            return
        }
        let x = Double((ui.px - box.x) * scale), y = Double((ui.py - box.y) * scale)
        if ui.wheel != 0, ui.isOver(box) {
            viewer.zoom(to: viewer.scale * pow(1.2, Double(ui.wheel)), aroundX: x, y: y)
            ui.wheel = 0
        }
        guard ui.holds("viewer", box) else { return }
        if ui.pressed {
            lastPan = (ui.px, ui.py)
            if ui.doubleClick {
                if viewer.fits {
                    viewer.zoom(to: 1, aroundX: x, y: y)
                } else {
                    viewer.zoomToFit()
                }
            }
        } else if ui.isDown {
            viewer.pan(byX: Double((ui.px - lastPan.x) * scale), y: Double((ui.py - lastPan.y) * scale))
            lastPan = (ui.px, ui.py)
        }
    }

    private func drawViewer(_ box: Box, texture: GPUTexture?) {
        window.fill(box, Theme.canvas)
        if let texture {
            window.draw(texture, in: box)
        } else if model.selectedItem == nil {
            let video = Media.isAvailable
            ui.label(video ? "Drop photos and videos here" : "Drop photos here", Box(x: box.x, y: box.midY - 44, w: box.w, h: 24), size: 14,
                     weight: Theme.semibold, align: .center, Theme.textSecondary)
            ui.label(video ? "MOV and MP4 clips, JPEG, PNG, TIFF and Nikon D300 raw files" : "JPEG, PNG, TIFF and Nikon D300 raw files",
                     Box(x: box.x, y: box.midY - 20, w: box.w, h: 20), align: .center, Theme.textQuiet)
            if ui.button("open", "Open…", Box(x: box.midX - 44, y: box.midY + 12, w: 88, h: Theme.control)) {
                ui.later.append { [self] in openFiles() }
            }
        }
        if model.isLoading {
            let pill = Box(x: box.midX - 70, y: box.midY - 16, w: 140, h: 32)
            window.fill(pill, radius: Theme.radiusSurface, Theme.raised)
            window.frame(pill, radius: Theme.radiusSurface, line: 1, Theme.ring)
            ui.label(model.selectedIsVideo ? "Opening…" : "Developing…", pill, align: .center, Theme.textPrimary)
        }
        if model.showOriginal, texture != nil {
            let tag = Box(x: box.x + Theme.x3, y: box.y + Theme.x3, w: 66, h: 22)
            window.fill(tag, radius: Theme.radiusInner, 0x000000A6)
            ui.label("Original", tag, size: 11, align: .center, Theme.textPrimary)
        }
    }

    // MARK: The bar at the top

    private func drawBar(_ bar: Box) {
        window.fill(bar, Theme.background)
        window.fill(Box(x: bar.x, y: bar.maxY - 1, w: bar.w, h: 1), Theme.hairline)
        let item = model.selectedItem
        let has = item != nil
        let y = bar.y + (bar.h - Theme.control) / 2

        // From the right: Export, Presets, Original, the two sizes and their readout.
        var x = bar.maxX - Theme.x2
        func place(_ width: Float) -> Box {
            x -= width
            let box = Box(x: x, y: y, w: width, h: Theme.control)
            x -= Theme.x1
            return box
        }
        if ui.button("export", "Export", place(72), kind: .primary, enabled: model.canExport) {
            panel = .export
        }
        x -= Theme.x1
        let presets = place(84)
        if ui.button("presets", "Presets", Box(x: presets.x, y: presets.y, w: presets.w - 14, h: presets.h), kind: .quiet, enabled: has) {
            ui.later.append { [self] in presetMenu(under: presets) }
        }
        ui.chevron(presets.maxX - 12, presets.midY, has ? Theme.textQuiet : Theme.textDisabled)
        if ui.button("original", "Original", place(68), kind: .quiet, enabled: has, isOn: model.showOriginal) {
            // After the frame: it may load another LUT, which is Direct3D's work.
            ui.later.append { [self] in model.showOriginal.toggle() }
        }
        if ui.button("zoom.actual", "100%", place(48), kind: .quiet, enabled: viewer.hasImage, size: 12) {
            viewer.zoomToActualSize()
        }
        if ui.button("zoom.fit", "Fit", place(36), kind: .quiet, enabled: viewer.hasImage, size: 12) {
            viewer.zoomToFit()
        }
        let readout = place(44)
        ui.label(viewer.hasImage ? "\(viewer.zoomPercent)%" : "", readout, size: 11, weight: Theme.regular, align: .right, Theme.textQuiet)

        // The file's name, with the camera after it while there is room for both.
        let room = max(x - Theme.x4 - bar.x, 0)
        if let item {
            let nameWidth = min(window.textWidth(item.name, size: 14, weight: Theme.semibold) + 2, room)
            ui.label(item.name, Box(x: bar.x + Theme.x4, y: bar.y, w: nameWidth, h: bar.h), size: 14, weight: Theme.semibold, Theme.textPrimary)
            if let camera = item.camera, room - nameWidth > 80 {
                ui.label(camera, Box(x: bar.x + Theme.x4 + nameWidth + Theme.x2, y: bar.y + 1, w: room - nameWidth - Theme.x2, h: bar.h),
                         weight: Theme.regular, Theme.textQuiet)
            }
        } else {
            ui.label("EVS Color", Box(x: bar.x + Theme.x4, y: bar.y, w: room, h: bar.h), size: 14, weight: Theme.semibold, Theme.textTertiary)
        }
    }

    private func presetMenu(under box: Box) {
        var entries: [MenuEntry] = [.item("Save as Preset…", Command.savePreset.rawValue)]
        if !model.presets.isEmpty {
            entries.append(.separator)
            for (index, preset) in model.presets.enumerated() {
                entries.append(.item(preset.name, Command.presetBase + index))
            }
            entries.append(.separator)
            entries.append(.menu("Delete Preset", model.presets.enumerated().map { .item($1.name, 2000 + $0) }))
        }
        let chosen = window.popup(entries, x: box.x, y: box.maxY + 2)
        if chosen >= 2000 {
            if chosen - 2000 < model.presets.count {
                model.deletePreset(model.presets[chosen - 2000])
            }
        } else if chosen > 0 {
            perform(chosen)
        }
    }

    // MARK: The open files

    private func drawStrip(_ strip: Box) {
        window.fill(strip, Theme.background)
        window.fill(Box(x: strip.x, y: strip.y, w: strip.w, h: 1), Theme.hairline)
        let w = App.thumbnail.w, h = App.thumbnail.h
        let pitch = w + Theme.x3
        let content = Float(model.items.count + 1) * pitch + Theme.x3
        let most = max(content - strip.w, 0)
        if ui.wheel != 0, ui.isOver(strip) {
            stripScroll -= ui.wheel * pitch
            ui.wheel = 0
        }
        stripScroll = min(max(stripScroll, 0), most)
        window.pushClip(strip)
        var x = strip.x + Theme.x3 - stripScroll
        let top = strip.y + Theme.x3
        for item in model.items {
            defer { x += pitch }
            let box = Box(x: x, y: top, w: w, h: h)
            guard box.maxX > strip.x, box.x < strip.maxX else { continue }
            let id = "file.\(item.name)"
            let cell = Box(x: x, y: top, w: w, h: h + 22)
            let hot = ui.hot(id, cell)
            window.fill(box, radius: Theme.radiusInner, Theme.raised)
            if let thumbnail = item.thumbnail {
                // The whole of it, in the middle of its place.
                let fit = min(w / Float(thumbnail.width), h / Float(thumbnail.height))
                let tw = Float(thumbnail.width) * fit, th = Float(thumbnail.height) * fit
                window.draw(thumbnail, in: Box(x: box.midX - tw / 2, y: box.midY - th / 2, w: tw, h: th), radius: Theme.radiusInner)
            }
            let shown = item.id == model.selectedID
            if shown {
                window.frame(box.inset(-2, -2), radius: Theme.radiusInner + 2, line: 2, Theme.active)
            } else if model.isSelected(item.id) {
                window.frame(box.inset(-2, -2), radius: Theme.radiusInner + 2, line: 2, Theme.textQuiet)
            } else if hot {
                window.frame(box.inset(-1, -1), radius: Theme.radiusInner + 1, line: 1, Theme.ringStrong)
            }
            ui.label(item.name, Box(x: x, y: box.maxY + 4, w: w, h: 16), size: 11, weight: Theme.regular, align: .center,
                     shown ? Theme.textPrimary : Theme.textQuiet)
            // Taking a file off the list, on the one the pointer is over.
            let close = Box(x: box.maxX - 20, y: box.y + 2, w: 18, h: 18)
            var removed = false
            if hot {
                window.fill(close, radius: 9, 0x000000B3)
                window.line(close.midX - 3.5, close.midY - 3.5, close.midX + 3.5, close.midY + 3.5, width: 1.3, Theme.textPrimary)
                window.line(close.midX + 3.5, close.midY - 3.5, close.midX - 3.5, close.midY + 3.5, width: 1.3, Theme.textPrimary)
                if ui.click(id + ".remove", close) {
                    removed = true
                    ui.later.append { [self] in model.remove(item.id) }
                }
            }
            if !removed, ui.click(id, cell) {
                // After the frame: showing another file is Direct3D's work.
                let control = ui.control, shift = ui.shift
                ui.later.append { [self] in model.click(item.id, control: control, shift: shift) }
            }
            if ui.rightPressed, ui.isOver(cell) {
                ui.later.append { [self] in fileMenu(item, x: ui.px, y: ui.py) }
            }
        }
        // And a place to add more.
        let add = Box(x: x, y: top, w: w, h: h)
        let hot = ui.hot("add", add)
        window.frame(add, radius: Theme.radiusInner, line: 1, hot ? Theme.textQuiet : Theme.surfaceRaised)
        window.line(add.midX - 6, add.midY, add.midX + 6, add.midY, width: 1.5, hot ? Theme.textPrimary : Theme.textQuiet)
        window.line(add.midX, add.midY - 6, add.midX, add.midY + 6, width: 1.5, hot ? Theme.textPrimary : Theme.textQuiet)
        if ui.click("add", add) {
            ui.later.append { [self] in openFiles() }
        }
        window.popClip()
    }

    private func fileMenu(_ item: MediaItem, x: Float, y: Float) {
        let count = model.pasteTargets(for: item.id).count
        let onto = count > 1 ? " onto \(count) Files" : ""
        let pastes = model.hasClipboard
        let chosen = window.popup([
            .item("Copy Grade", 1),
            .item("Paste All\(onto)", 2, disabled: !pastes),
            .item("Paste Grade Only\(onto)", 3, disabled: !pastes),
            .item("Paste Effects Only\(onto)", 4, disabled: !pastes),
            .item("Paste Masks Only\(onto)", 5, disabled: !pastes),
            .separator,
            .item("Show in Explorer", 6),
            .item("Remove from List", 7),
        ], x: x, y: y)
        switch chosen {
        case 1: model.copyGrade(of: item.id)
        case 2: model.paste(.all, onto: item.id)
        case 3: model.paste(.grade, onto: item.id)
        case 4: model.paste(.effects, onto: item.id)
        case 5: model.paste(.masks, onto: item.id)
        case 6: Window.reveal(item.url)
        case 7: model.remove(item.id)
        default: break
        }
    }

    // MARK: Notices

    private func toastBox(in view: Box) -> Box? {
        guard let toast = model.toast else { return nil }
        let text = window.textWidth(toast.text, size: 12, weight: Theme.medium)
        let action = toast.actionTitle.map { window.textWidth($0, size: 12, weight: Theme.semibold) + Theme.x4 + Theme.x2 } ?? 0
        let w = min(text + action + Theme.x4 * 2 + 2, view.w - Theme.x6 * 2)
        return Box(x: view.midX - w / 2, y: view.maxY - 36 - Theme.x4, w: w, h: 36)
    }

    private func drawToast(_ box: Box?) {
        guard let box, let toast = model.toast else { return }
        window.fill(box, radius: Theme.radiusSurface, Theme.surface)
        window.frame(box, radius: Theme.radiusSurface, line: 1, Theme.ringStrong)
        var room = box.w - Theme.x4 * 2
        if let title = toast.actionTitle {
            let w = window.textWidth(title, size: 12, weight: Theme.semibold) + Theme.x4
            let button = Box(x: box.maxX - w - Theme.x2, y: box.y + 5, w: w, h: box.h - 10)
            if ui.button("toast.action", title, button, kind: .quiet, size: 12) {
                ui.later.append { [self] in model.performToastAction() }
            }
            room -= w + Theme.x2
        }
        ui.label(toast.text, Box(x: box.x + Theme.x4, y: box.y, w: room, h: box.h), Theme.textPrimary)
    }

    // MARK: Panels over the window

    /// A movie is being written: how far it is, and a way to stop it.
    private func drawExportProgress(_ job: VideoExportJob, size: (width: Float, height: Float, scale: Float)) {
        window.fill(Box(x: 0, y: 0, w: size.width, h: size.height), Theme.scrim)
        let w: Float = 380, h: Float = 148
        let card = Box(x: (size.width - w) / 2, y: (size.height - h) / 2, w: w, h: h)
        window.fill(card, radius: Theme.radiusSurface, Theme.raised)
        window.frame(card, radius: Theme.radiusSurface, line: 1, Theme.ringStrong)
        let inner = card.inset(Theme.x6, Theme.x6)
        ui.label("Exporting \(job.destination.lastPathComponent)", Box(x: inner.x, y: inner.y, w: inner.w, h: 20), size: 14,
                 weight: Theme.semibold, Theme.textPrimary)
        let line = Box(x: inner.x, y: inner.y + 20 + Theme.x4, w: inner.w, h: 4)
        window.fill(line, radius: 2, Theme.surfaceRaised)
        let done = Float(min(max(job.progress, 0), 1))
        if done > 0 {
            window.fill(Box(x: line.x, y: line.y, w: max(line.w * done, 4), h: line.h), radius: 2, Theme.active)
        }
        ui.mark("exporting.progress", line)
        let buttons = Box(x: inner.x, y: inner.maxY - Theme.control, w: inner.w, h: Theme.control)
        ui.label("\(Int((job.progress * 100).rounded())) %", Box(x: inner.x, y: buttons.y, w: 80, h: buttons.h), weight: Theme.regular,
                 Theme.textTertiary)
        if ui.button("exporting.cancel", "Cancel", Box(x: buttons.maxX - 80, y: buttons.y, w: 80, h: buttons.h)) {
            model.cancelExport()
        }
    }

    /// The choices for writing a clip, in the export panel.
    private func videoExportOptions(_ inner: Box, from top: Float) {
        var y = top
        func field(_ title: String) -> Box {
            ui.label(title, Box(x: inner.x, y: y, w: Theme.rowLabel, h: Theme.control))
            let box = Box(x: inner.x + Theme.rowLabel + Theme.x2, y: y, w: inner.w - Theme.rowLabel - Theme.x2, h: Theme.control)
            y += Theme.control + Theme.x2
            return box
        }
        // Only what this PC can write is offered.
        let codecs = MovieWriter.Codec.offered.filter { model.canWrite($0) }
        let codec = model.exportCodec
        if let chosen = ui.segmented("export.codec", codecs.map(\.shortName), selected: codecs.firstIndex(of: codec) ?? 0, field("Format")) {
            model.videoExport.codec = codecs[chosen]
        }
        // ProRes has one file type and one quality; the two choices stay in place and
        // show what will be used.
        let isProRes = codec == .proRes422HQ
        let containers = VideoExportOptions.Container.allCases
        var options = model.videoExport
        options.codec = codec
        if let chosen = ui.segmented("export.container", containers.map { "." + $0.fileExtension },
                                     selected: containers.firstIndex(of: options.effectiveContainer) ?? 0, field("File type"), enabled: !isProRes) {
            model.videoExport.container = containers[chosen]
        }
        let qualities = VideoExportOptions.Quality.allCases
        if let chosen = ui.segmented("export.videoQuality", qualities.map(\.displayName),
                                     selected: qualities.firstIndex(of: model.videoExport.quality) ?? 0, field("Quality"), enabled: !isProRes) {
            model.videoExport.quality = qualities[chosen]
        }
        // Two short lines: a line of text is not broken here.
        let note = isProRes ? ["ProRes is always a .mov, at its own fixed quality.", "The files are large."]
            : !model.canWrite(.hevc10) ? ["Written upright in Rec.709, with its sound.", "10-bit HEVC takes a graphics card that encodes it."]
            : ["Written upright in Rec.709, with its sound."]
        for line in note {
            window.text(line, in: Box(x: inner.x, y: y, w: inner.w, h: 16), size: 11, weight: Theme.regular, Theme.textQuiet)
            y += 16
        }
    }

    private func drawPanel(size: (width: Float, height: Float, scale: Float)) {
        if let job = model.exportJob {
            drawExportProgress(job, size: size)
            return
        }
        guard let panel else { return }
        window.fill(Box(x: 0, y: 0, w: size.width, h: size.height), Theme.scrim)
        let isVideo = model.selectedIsVideo
        let w: Float = isVideo && panel == .export ? 420 : 380
        let h: Float = panel == .export ? (isVideo ? 270 : 212) : 164
        let card = Box(x: (size.width - w) / 2, y: (size.height - h) / 2, w: w, h: h)
        window.fill(card, radius: Theme.radiusSurface, Theme.raised)
        window.frame(card, radius: Theme.radiusSurface, line: 1, Theme.ringStrong)
        let inner = card.inset(Theme.x6, Theme.x6)
        var y = inner.y
        let buttons = Box(x: inner.x, y: inner.maxY - Theme.control, w: inner.w, h: Theme.control)
        switch panel {
        case .export where isVideo:
            ui.label("Export", Box(x: inner.x, y: y, w: inner.w, h: 20), size: 14, weight: Theme.semibold, Theme.textPrimary)
            videoExportOptions(inner, from: y + 20 + Theme.x4)
            if ui.button("export.cancel", "Cancel", Box(x: buttons.maxX - 96 - Theme.x2 - 80, y: buttons.y, w: 80, h: buttons.h)) {
                closePanel()
            }
            if ui.button("export.go", "Export…", Box(x: buttons.maxX - 96, y: buttons.y, w: 96, h: buttons.h), kind: .primary)
                || ui.enterPressed {
                ui.later.append { [self] in runExport() }
            }
        case .export:
            ui.label("Export", Box(x: inner.x, y: y, w: inner.w, h: 20), size: 14, weight: Theme.semibold, Theme.textPrimary)
            y += 20 + Theme.x4
            let formats = PhotoFormat.writable
            ui.label("Format", Box(x: inner.x, y: y, w: Theme.rowLabel, h: Theme.control))
            if let chosen = ui.segmented("export.format", formats.map { $0 == .tiff ? "TIFF" : $0.displayName },
                                         selected: formats.firstIndex(of: model.photoFormat) ?? 0,
                                         Box(x: inner.x + Theme.rowLabel + Theme.x2, y: y, w: inner.w - Theme.rowLabel - Theme.x2, h: Theme.control)) {
                model.photoFormat = formats[chosen]
            }
            y += Theme.control + Theme.x2
            let lossy = model.photoFormat == .jpeg
            if let quality = ui.sliderRow("export.quality", "Quality", Box(x: inner.x, y: y, w: inner.w, h: Theme.control),
                                          value: lossy ? model.photoQuality * 100 : 100, range: 10...100, standard: 10, enabled: lossy) {
                model.photoQuality = (quality / 100 * 100).rounded() / 100
            }
            y += Theme.control
            ui.label(lossy ? "8 bits a colour" : "16 bits a colour, nothing lost", Box(x: inner.x, y: y, w: inner.w, h: 20), size: 11,
                     weight: Theme.regular, Theme.textQuiet)
            if ui.button("export.cancel", "Cancel", Box(x: buttons.maxX - 96 - Theme.x2 - 80, y: buttons.y, w: 80, h: buttons.h)) {
                closePanel()
            }
            if ui.button("export.go", "Export…", Box(x: buttons.maxX - 96, y: buttons.y, w: 96, h: buttons.h), kind: .primary)
                || ui.enterPressed {
                ui.later.append { [self] in runExport() }
            }
        case .presetName:
            ui.label("Save as Preset", Box(x: inner.x, y: y, w: inner.w, h: 20), size: 14, weight: Theme.semibold, Theme.textPrimary)
            y += 20 + Theme.x4
            let entered = ui.textField("preset.name", Box(x: inner.x, y: y, w: inner.w, h: Theme.control), text: &presetName, placeholder: "Name")
            let named = !presetName.trimmingCharacters(in: .whitespaces).isEmpty
            if ui.button("preset.cancel", "Cancel", Box(x: buttons.maxX - 80 - Theme.x2 - 80, y: buttons.y, w: 80, h: buttons.h)) {
                closePanel()
            }
            if (ui.button("preset.save", "Save", Box(x: buttons.maxX - 80, y: buttons.y, w: 80, h: buttons.h), kind: .primary, enabled: named)
                || entered) && named {
                model.savePreset(named: presetName)
                closePanel()
            }
        }
    }

    // MARK: - For the check that works the app from outside

    /// Writes where every control is on the screen, in pixels, and a few words on the
    /// state of things, so that a script can find a control, click it with the real
    /// pointer and see what came of it.
    private func writeMap(scale: Float) {
        guard let mapPath else { return }
        let origin = window.origin
        var lines = [
            "@frame \(frames)",
            "@busy \(model.isLoading || model.items.contains { !$0.thumbnailTried } || (model.player?.isJumping ?? false) ? 1 : 0)",
            "@selected \(model.selectedItem?.name ?? "")",
            "@files \(model.items.count)",
            "@zoom \(viewer.hasImage ? viewer.zoomPercent : 0)",
            "@focus \(focus ? 1 : 0)",
            "@panel \(model.exportJob != nil ? "exporting" : panel == nil ? "" : panel == .export ? "export" : "preset")",
            "@video \(model.selectedIsVideo && model.player != nil ? 1 : 0)",
            "@playing \((model.player?.isPlaying ?? false) ? 1 : 0)",
            "@time \(String(format: "%.4f", model.player?.time ?? 0))",
            "@frame-time \(String(format: "%.4f", model.frameTime ?? -1))",
            "@duration \(String(format: "%.4f", model.player?.duration ?? 0))",
            "@progress \(String(format: "%.3f", model.exportJob?.progress ?? 0))",
            "@toast \(model.toast?.text ?? "")",
            "@render \(String(format: "%.3f", viewer.lastRenderTime))",
        ]
        for entry in ui.map {
            let b = entry.box
            lines.append("\(entry.id)\t\(origin.x + Int(b.x * scale))\t\(origin.y + Int(b.y * scale))\t\(Int(b.w * scale))\t\(Int(b.h * scale))")
        }
        try? Data(lines.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: mapPath), options: .atomic)
    }
}
