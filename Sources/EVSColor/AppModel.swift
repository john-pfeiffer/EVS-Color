import AppKit
import AVFoundation
import Combine
import EVSColorCore
import EVSColorRender
import SwiftUI
import UniformTypeIdentifiers

struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var grade: GradeSettings
}

struct AlertMessage: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

struct ExportJob: Equatable {
    var name: String
    var progress: Double
}

/// The pages of the inspector.
enum InspectorTab: String, CaseIterable, Identifiable {
    case grade, effects, masks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grade: return "Grade"
        case .effects: return "Effects"
        case .masks: return "Masks"
        }
    }
}

/// A short notice shown over the viewer, with at most one action.
struct ToastMessage: Identifiable {
    let id = UUID()
    /// One line. A file name in it may be cut in the middle to fit.
    var text: String
    var actionTitle: String?
    var action: (() -> Void)?
}

/// The two ends of the stretch of a clip that changes speed.
enum SpeedMarker {
    case start, end
}

/// Collects file URLs delivered on background queues during a drop.
private final class DroppedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    var all: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

/// What was open when the app was last used.
private struct SessionState: Codable {
    var files: [String] = []
    var selected: String?
    var selectedMask: UUID?
}

/// Announces changes to the grade. Only the views that show the grade listen to it, so
/// while a slider is dragged the rest of the window, and the menu bar, are not worked
/// out again on every step.
final class GradeChanges: ObservableObject {}

/// Everything the windows show: the media list, the selected file's grade, the LUT
/// library and presets. It also keeps those on disk between launches.
@MainActor
final class AppModel: ObservableObject {
    // MARK: State

    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var selectedID: UUID?
    /// Files picked in the media strip along with the one that is shown, to paste onto.
    @Published private(set) var alsoSelected: Set<UUID> = []
    @Published private(set) var isLoading = false

    /// The grade of the selected file. Every change is pushed straight to the viewer.
    /// It is announced through `gradeChanges` rather than to everything that watches
    /// the model: a view that shows any part of the grade must listen to that.
    var grade = GradeSettings() {
        willSet {
            gradeChanges.objectWillChange.send()
        }
        didSet {
            if grade != oldValue {
                gradeDidChange(from: oldValue)
            }
        }
    }

    let gradeChanges = GradeChanges()

    @Published var selectedMaskID: UUID? {
        didSet {
            pushOverlay()
            if selectedMaskID != oldValue, !isRestoring {
                saveSession()
            }
        }
    }

    /// Tints the selected mask's area red in the viewer.
    @Published var showMaskOverlay = true {
        didSet { pushOverlay() }
    }

    /// The page of the inspector that is open. A mask is outlined and can be dragged in
    /// the viewer only while the Masks page is open, and the centre of a blur only on the
    /// Effects page, so they never get in the way of judging the picture.
    @Published var inspectorTab = InspectorTab(rawValue: UserDefaults.standard.string(forKey: "inspectorTab") ?? "") ?? .grade {
        didSet {
            guard inspectorTab != oldValue else { return }
            UserDefaults.standard.set(inspectorTab.rawValue, forKey: "inspectorTab")
            pushOverlay()
        }
    }

    /// The colour whose sliders the colour mixer is showing.
    @Published var mixerBand = MixerBand.red

    /// Before/after: shows the file untouched.
    @Published var showOriginal = false {
        didSet {
            viewer.bypass = showOriginal
            if showOriginal != oldValue, grade.original != nil {
                syncLUTs()
            }
        }
    }

    /// The window fills the screen.
    @Published private(set) var isFullScreen = false

    /// Full screen is focus mode: the picture alone, with the panels waiting at the
    /// screen's edges. Turning this off keeps the panels in view in full screen too.
    @Published var hidesPanelsInFullScreen = UserDefaults.standard.object(forKey: "hidesPanelsInFullScreen") as? Bool ?? true {
        didSet {
            guard hidesPanelsInFullScreen != oldValue else { return }
            UserDefaults.standard.set(hidesPanelsInFullScreen, forKey: "hidesPanelsInFullScreen")
            pushOverlay()
            viewer.fillsView = isFocusMode
            if !isFocusMode {
                retireFocusHint()
            }
        }
    }

    /// In focus mode, whether the inspector has been brought in from its edge.
    @Published var isInspectorRevealed = false {
        didSet {
            if isInspectorRevealed != oldValue {
                pushOverlay()
            }
        }
    }

    @Published private(set) var lutNames: [String] = []
    @Published private(set) var presets: [Preset] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var hasClipboard = false
    @Published private(set) var exportJob: ExportJob?
    @Published var alert: AlertMessage?
    @Published var showExport = false
    @Published var showPresetPrompt = false
    @Published private(set) var toast: ToastMessage?

    @Published var videoExport = VideoExportOptions()
    @Published var photoFormat = PhotoFormat.jpeg
    @Published var photoQuality = 0.92

    let viewer = ViewerController()
    let player = PlayerController()
    private let library = Library()

    private var grades: [String: GradeSettings] = [:]
    private var cameraDefaults: [String: InputSettings] = [:]
    private var lutCache: [String: CubeLUT] = [:]
    /// While a photo is decoded again for another profile: the input settings the
    /// picture still on screen was decoded for.
    private var shownInput: InputSettings?
    /// The last conversion LUT made for a raw file, and what it was made for.
    private var rawConversion: (key: String?, lut: CubeLUT)?
    private var loadedTechLUT: String?
    private var loadedLookLUT: String?
    private var undoStack: [GradeSettings] = []
    private var redoStack: [GradeSettings] = []
    private var interactionStart: GradeSettings?
    private var clipboard: GradeSettings?
    private var isRestoring = false
    private var loadGeneration = 0
    private var saveTask: Task<Void, Never>?
    private var exporter: VideoExporter?
    private var keyMonitor: Any?
    private var toastTask: Task<Void, Never>?
    private var focusHint: UUID?
    private var focusHintTask: Task<Void, Never>?

    static let shared = AppModel()

    init() {
        grades = library.load([String: GradeSettings].self, from: "grades.json") ?? [:]
        presets = library.load([Preset].self, from: "presets.json") ?? []
        cameraDefaults = library.load([String: InputSettings].self, from: "cameras.json") ?? [:]
        // The Nikon D300's Picture Controls, as looks for any picture.
        library.addOnce(PictureControl.libraryLooks.map(\.lutName)) { name in
            PictureControl.libraryLooks.first { $0.lutName == name }?.cube()
        }
        lutNames = library.lutNames()
        viewer.model = self
        viewer.player = player
        installKeyMonitor()
        if let session = library.load(SessionState.self, from: "session.json") {
            let urls = session.files.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                addFiles(urls, select: session.selected.map { URL(fileURLWithPath: $0) }, mask: session.selectedMask)
            }
        }
    }

    var selectedItem: MediaItem? {
        items.first { $0.id == selectedID }
    }

    /// Every file that is selected: the one shown, and any picked along with it.
    var selection: [MediaItem] {
        items.filter { $0.id == selectedID || alsoSelected.contains($0.id) }
    }

    var selectedMask: MaskLayer? {
        grade.masks.first { $0.id == selectedMaskID }
    }

    /// The selected mask while the Masks page is open and in view: the one drawn and
    /// dragged in the viewer.
    var editableMask: MaskLayer? {
        inspectorTab == .masks && isInspectorInView ? selectedMask : nil
    }

    /// The centre of a zoom or spin blur while the Effects page is open and in view.
    var editableBlurCenter: MaskPoint? {
        guard inspectorTab == .effects, isInspectorInView, grade.blur.isOn, grade.blur.style.hasCenter else { return nil }
        return MaskPoint(x: grade.blur.centerX, y: grade.blur.centerY)
    }

    // MARK: - Focus mode

    /// Only the picture is on screen.
    var isFocusMode: Bool {
        isFullScreen && hidesPanelsInFullScreen
    }

    var isInspectorInView: Bool {
        !isFocusMode || isInspectorRevealed
    }

    /// The window reports that it is entering or leaving full screen.
    func setFullScreen(_ fullScreen: Bool) {
        guard fullScreen != isFullScreen else { return }
        // Nothing slides here: macOS animates the whole window from one arrangement
        // to the other, and needs the new one in place before it starts.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isFullScreen = fullScreen
            if !fullScreen {
                isInspectorRevealed = false
            }
        }
        pushOverlay()
        viewer.fillsView = isFocusMode
        focusHintTask?.cancel()
        if isFocusMode {
            // Once the window has arrived, so the hint is seen coming in.
            focusHintTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled, let self, self.isFocusMode else { return }
                self.showFocusHint()
            }
        } else {
            retireFocusHint()
        }
    }

    /// The Focus Mode command. From a window it enters full screen with the panels
    /// hidden; in full screen it hides the panels or brings them back.
    func toggleFocusMode() {
        if isFullScreen {
            hidesPanelsInFullScreen.toggle()
        } else {
            hidesPanelsInFullScreen = true
            viewer.window?.toggleFullScreen(nil)
        }
    }

    /// The first few times, says where the controls have gone and offers them back.
    private func showFocusHint() {
        let shown = UserDefaults.standard.integer(forKey: "focusHintsShown")
        guard shown < 3 else { return }
        UserDefaults.standard.set(shown + 1, forKey: "focusHintsShown")
        let hint = ToastMessage(text: "Controls are at the screen edges", actionTitle: "Show panels", action: { [weak self] in
            self?.hidesPanelsInFullScreen = false
        })
        focusHint = hint.id
        showToast(hint, for: 8)
    }

    /// The hint is about focus mode only: it goes as soon as the panels are back.
    private func retireFocusHint() {
        if let focusHint, toast?.id == focusHint {
            dismissToast()
        }
        focusHint = nil
    }

    /// A dialog is open over the window.
    var isModalOpen: Bool {
        showExport || showPresetPrompt || alert != nil
    }

    // MARK: - Keyboard

    /// Single-key shortcuts for the viewer: Space plays, the arrow keys step a frame,
    /// and holding backslash shows the original. They are handled here rather than as
    /// menu shortcuts so they never swallow typing in a text field or a save panel.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, self.handleKey(event) else { return event }
            return nil
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === viewer.window, window.attachedSheet == nil,
              !isModalOpen, !PopupCenter.shared.isMenuOpen,
              !(window.firstResponder is NSText),
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let isDown = event.type == .keyDown
        // Escape leaves focus mode, as it leaves a full-screen video anywhere else.
        if event.keyCode == 53, isFocusMode {
            if isDown, !event.isARepeat {
                window.toggleFullScreen(nil)
            }
            return true
        }
        guard selectedItem != nil else { return false }
        if event.charactersIgnoringModifiers == "\\" {
            if !event.isARepeat {
                showOriginal = isDown
            }
            return true
        }
        // With keyboard navigation on, Space and the arrows belong to the control that
        // has focus, if one does.
        guard isDown, selectedItem?.kind == .video, !KeyboardFocus.shared.isOnControl else { return false }
        switch event.keyCode {
        case 49: // space
            if !event.isARepeat {
                player.togglePlay()
            }
            return true
        case 123: // left arrow
            player.step(-1)
            return true
        case 124: // right arrow
            player.step(1)
            return true
        default:
            break
        }
        // In and out, as in every editor: the ends of the stretch that changes speed.
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "i":
            if !event.isARepeat {
                setSpeedMarker(.start)
            }
            return true
        case "o":
            if !event.isARepeat {
                setSpeedMarker(.end)
            }
            return true
        default:
            return false
        }
    }

    // MARK: - Media

    /// Shows the standard Open panel for photos, videos and LUTs.
    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        var types: [UTType] = [.movie, .video, .image]
        if let cube = UTType(filenameExtension: "cube") { types.append(cube) }
        panel.allowedContentTypes = types
        panel.message = "Choose photos, videos or .cube LUTs"
        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    /// Adds files to the media strip (and LUTs to the LUT library), then selects
    /// `select` if given, otherwise the first file added.
    func addFiles(_ urls: [URL], select preferred: URL? = nil, mask restoredMask: UUID? = nil) {
        let all = MediaProbe.expand(urls)
        let luts = all.filter { MediaProbe.isLUT($0) }
        if !luts.isEmpty {
            importLUTs(luts)
        }
        let media = all.filter { !MediaProbe.isLUT($0) }
        guard !media.isEmpty else { return }
        Task {
            var firstID: UUID?
            var rejected: [String] = []
            for url in media {
                if let existing = items.first(where: { $0.url == url }) {
                    firstID = firstID ?? existing.id
                    continue
                }
                guard let kind = MediaProbe.kind(of: url) else {
                    rejected.append(url.lastPathComponent)
                    continue
                }
                // A raw file the app develops itself says what it is; reading it takes a
                // moment, so not here on the main thread.
                let raw = await Task.detached { MediaProbe.raw(of: url, kind: kind) }.value
                var camera = raw?.camera
                if camera == nil {
                    camera = await MediaProbe.camera(of: url, kind: kind)
                }
                let lens = await MediaProbe.recordedLens(of: url, kind: kind)
                let item = MediaItem(url: url, kind: kind, camera: camera, recordedLens: lens, rawControl: raw?.control)
                items.append(item)
                firstID = firstID ?? item.id
                let id = item.id
                Task {
                    let image = await MediaProbe.thumbnail(of: url, kind: kind)
                    if let index = items.firstIndex(where: { $0.id == id }) {
                        items[index].thumbnail = image
                    }
                }
            }
            let target = preferred.flatMap { url in items.first { $0.url == url }?.id } ?? firstID
            if let target {
                select(target)
                if let restoredMask, grade.masks.contains(where: { $0.id == restoredMask }) {
                    selectedMaskID = restoredMask
                }
            }
            if !rejected.isEmpty {
                alert = AlertMessage(
                    title: "Some files were skipped",
                    message: "These are not photos, videos or .cube LUTs: " + rejected.joined(separator: ", "))
            }
            saveSession()
        }
    }

    func handleDrop(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        let collected = DroppedURLs()
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    collected.append(url)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            let urls = collected.all
            Task { @MainActor [weak self] in
                self?.addFiles(urls)
            }
        }
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let wasSelected = id == selectedID
        items.remove(at: index)
        if alsoSelected.contains(id) {
            alsoSelected.remove(id)
        }
        if wasSelected {
            let next = items.isEmpty ? nil : items[min(index, items.count - 1)].id
            select(next)
        }
        saveSession()
    }

    /// A click on a file in the media strip. With ⌘ the file joins the selection or
    /// leaves it, with ⇧ everything from the shown file up to it is selected, and a plain
    /// click shows the file by itself.
    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags = []) {
        guard let shown = selectedID else {
            select(id)
            return
        }
        if modifiers.contains(.control), id == shown || alsoSelected.contains(id) {
            // A Control-click for the menu of the selection leaves the selection as it is.
        } else if modifiers.contains(.command) {
            // The file on show is always part of the selection.
            if id != shown {
                alsoSelected.formSymmetricDifference([id])
            }
        } else if modifiers.contains(.shift), let from = items.firstIndex(where: { $0.id == shown }),
                  let to = items.firstIndex(where: { $0.id == id }) {
            alsoSelected = Set(items[min(from, to)...max(from, to)].map(\.id)).subtracting([shown])
        } else if id == shown {
            if !alsoSelected.isEmpty {
                alsoSelected = []
            }
        } else {
            select(id)
        }
    }

    func selectAll() {
        guard let shown = selectedID else { return }
        alsoSelected = Set(items.map(\.id)).subtracting([shown])
    }

    /// Shows a file, by itself.
    func select(_ id: UUID?) {
        guard id != selectedID else { return }
        endInteraction()
        if !alsoSelected.isEmpty {
            alsoSelected = []
        }
        selectedID = id
        undoStack = []
        redoStack = []
        updateUndoState()
        selectedMaskID = nil
        showOriginal = false
        shownInput = nil
        loadGeneration += 1
        let generation = loadGeneration

        guard let item = selectedItem else {
            player.unload()
            viewer.showNothing()
            isLoading = false
            return
        }

        isRestoring = true
        var opened = grades[item.url.path] ?? defaultGrade(for: item)
        if opened.input.profile == .nikonRaw, !item.isDevelopable {
            // The raw profile is for files the app develops itself.
            opened.input.profile = .standard
        }
        grade = opened
        isRestoring = false
        viewer.settings = grade
        syncLUTs()

        isLoading = true
        switch item.kind {
        case .photo:
            player.unload()
            loadPhoto(item, generation: generation, keepingView: false)
        case .video:
            Task {
                do {
                    try await player.load(url: item.url)
                    guard generation == loadGeneration else { return }
                    viewer.showVideo()
                    syncSpeed()
                } catch {
                    guard generation == loadGeneration else { return }
                    player.unload()
                    viewer.showNothing()
                    alert = AlertMessage(title: "Could not open \(item.name)", message: error.localizedDescription)
                }
                isLoading = false
            }
        }
        saveSession()
    }

    /// Decodes a photo and shows it. A raw file with the "Nikon D300 RAW" profile is
    /// developed by the app; with any other profile it is the picture macOS makes of it.
    private func loadPhoto(_ item: MediaItem, generation: Int, keepingView: Bool) {
        let develop = grade.input.profile == .nikonRaw
        Task {
            do {
                let photo = try await viewer.decodePhoto(item.url, develop: develop)
                guard generation == loadGeneration else { return }
                shownInput = nil
                if grade.input.profile == .nikonRaw, !photo.isDeveloped {
                    // The profile is for a file the app develops, and this is not one.
                    isRestoring = true
                    grade.input.profile = .standard
                    isRestoring = false
                }
                viewer.settings = grade
                syncLUTs()
                viewer.show(photo: photo, keepingView: keepingView)
            } catch {
                guard generation == loadGeneration else { return }
                shownInput = nil
                viewer.settings = grade
                syncLUTs()
                viewer.showNothing()
                alert = AlertMessage(title: "Could not open \(item.name)", message: error.localizedDescription)
            }
            isLoading = false
        }
    }

    /// A new file starts ungraded, with the input settings last used for its camera and
    /// the lens it was shot with straightened. The lens is not remembered per camera: a
    /// GoPro changes it from clip to clip.
    private func defaultGrade(for item: MediaItem) -> GradeSettings {
        var g = GradeSettings()
        if let key = item.memoryKey, let input = cameraDefaults[key] {
            g.input = input
        } else if item.isDevelopable {
            g.input.profile = .nikonRaw
        }
        if g.input.profile == .nikonRaw {
            if let control = item.rawControl {
                // A raw file opens with the Picture Control it was taken with.
                g.input.pictureControl = control
            } else {
                g.input.profile = .standard
            }
        }
        g.lens = item.defaultLens
        return g
    }

    // MARK: - Editing the grade

    private func gradeDidChange(from old: GradeSettings) {
        InteractionMeter.shared.noteChange()
        // Going to or from the app's own development of a raw file needs the file decoded
        // again. Until that is done the picture on screen stays as it was.
        let redevelops = !isRestoring && selectedItem?.kind == .photo
            && (grade.input.profile == .nikonRaw) != (old.input.profile == .nikonRaw)
        if redevelops, shownInput == nil {
            shownInput = old.input
        }
        if let shownInput, !isRestoring {
            var held = grade
            held.input = shownInput
            viewer.settings = held
        } else {
            viewer.settings = grade
            syncLUTs()
        }
        if grade.speed != old.speed {
            syncSpeed()
        }
        if let id = selectedMaskID, !grade.masks.contains(where: { $0.id == id }) {
            selectedMaskID = nil
        }
        guard !isRestoring, let item = selectedItem else { return }
        grades[item.url.path] = grade
        if grade.input != old.input, let key = item.memoryKey {
            cameraDefaults[key] = grade.input
        }
        if redevelops {
            loadGeneration += 1
            isLoading = true
            loadPhoto(item, generation: loadGeneration, keepingView: true)
        }
        scheduleSave()
    }

    // MARK: - Speed

    /// The shortest stretch of a clip that can change speed, in seconds.
    static let shortestStretch = 0.1

    /// The clip's change of speed worked out for its length, or nil when it plays as shot.
    var speedRamp: SpeedRamp? {
        player.speedRamp
    }

    /// Tells the player and the viewer how the clip's speed changes.
    private func syncSpeed() {
        let ramp = selectedItem?.kind == .video && player.isLoaded ? SpeedRamp(grade.speed, duration: player.duration) : nil
        if player.speedRamp != ramp {
            player.speedRamp = ramp
        }
        if viewer.speedRamp != ramp {
            viewer.speedRamp = ramp
        }
    }

    /// Switches the change of speed on or off. Switched on without a stretch to work on,
    /// it gets one: a quarter of the clip, from where the clip is now.
    func setSpeedOn(_ on: Bool) {
        let length = player.duration, now = player.currentTime
        change { g in
            g.speed.enabled = on
            guard on, length > 0 else { return }
            if g.speed.stops == 0 {
                g.speed.stops = SpeedSettings().stops
            }
            if g.speed.end - g.speed.start < min(AppModel.shortestStretch, length) || g.speed.start >= length {
                let usual = min(max(length / 4, 1), length)
                g.speed.start = min(max(now, 0), length - usual)
                g.speed.end = g.speed.start + usual
            }
        }
    }

    /// Moves one end of the stretch that changes speed: to where the clip is now, unless a
    /// time is given. A marker that is being dragged stops short of the other one; set
    /// any other way it takes the other along, and switches the change of speed on.
    func setSpeedMarker(_ marker: SpeedMarker, to time: Double? = nil, dragging: Bool = false) {
        guard selectedItem?.kind == .video, player.isLoaded, player.duration > 0 else { return }
        let length = player.duration, gap = min(AppModel.shortestStretch, length)
        let t = min(max(time ?? player.currentTime, 0), length)
        change { g in
            var s = g.speed
            let was = s.end - s.start
            // As long as it was, or a quarter of the clip if there was none yet.
            let usual = was >= gap ? was : min(max(length / 4, 1), length)
            switch marker {
            case .start:
                s.start = max(min(t, (dragging ? s.end : length) - gap), 0)
                if s.end < s.start + gap {
                    s.end = min(length, s.start + usual)
                }
            case .end:
                s.end = min(max(t, (dragging ? s.start : 0) + gap), length)
                if s.start > s.end - gap {
                    s.start = max(0, s.end - usual)
                }
            }
            if !dragging {
                s.enabled = true
                if s.stops == 0 {
                    s.stops = SpeedSettings().stops
                }
            }
            g.speed = s
        }
    }

    /// Makes an undoable change. While a slider is being dragged the whole drag is one
    /// undo step, recorded by `beginInteraction` / `endInteraction`.
    func change(_ body: (inout GradeSettings) -> Void) {
        guard selectedItem != nil else { return }
        var next = grade
        body(&next)
        guard next != grade else { return }
        if interactionStart == nil {
            pushUndo(grade)
        }
        grade = next
    }

    /// A slider or a handle is being dragged.
    var isInteracting: Bool {
        interactionStart != nil
    }

    func beginInteraction() {
        if interactionStart == nil {
            interactionStart = grade
            InteractionMeter.shared.begin()
        }
    }

    func endInteraction() {
        if let start = interactionStart, start != grade {
            pushUndo(start)
        }
        interactionStart = nil
        InteractionMeter.shared.end()
    }

    private func pushUndo(_ state: GradeSettings) {
        undoStack.append(state)
        if undoStack.count > 200 {
            undoStack.removeFirst(undoStack.count - 200)
        }
        redoStack = []
        updateUndoState()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func undo() {
        endInteraction()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(grade)
        grade = previous
        updateUndoState()
    }

    func redo() {
        endInteraction()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(grade)
        grade = next
        updateUndoState()
    }

    func binding<T: Equatable>(_ keyPath: WritableKeyPath<GradeSettings, T>) -> Binding<T> {
        Binding(
            get: { self.grade[keyPath: keyPath] },
            set: { value in self.change { $0[keyPath: keyPath] = value } })
    }

    /// The grade a file has now, whether or not it is the one on show.
    private func currentGrade(of item: MediaItem) -> GradeSettings {
        item.id == selectedID ? grade : grades[item.url.path] ?? defaultGrade(for: item)
    }

    /// Copies a file's whole grade: the shown file's, unless another is named.
    func copyGrade(of id: UUID? = nil) {
        guard let item = items.first(where: { $0.id == id ?? selectedID }) else { return }
        clipboard = currentGrade(of: item)
        hasClipboard = true
    }

    /// The files a paste goes to: the selection, or the one file whose own menu asked
    /// for it when that file is not part of the selection.
    func pasteTargets(for id: UUID? = nil) -> [MediaItem] {
        guard let id, id != selectedID, !alsoSelected.contains(id) else { return selection }
        return items.filter { $0.id == id }
    }

    /// Pastes the copied grade, or some parts of it, onto every selected file. The input,
    /// lens and speed sections are never pasted: they belong to the footage.
    func paste(_ parts: GradeParts = .all, onto id: UUID? = nil) {
        guard let clipboard else { return }
        let what = parts == .all ? "everything" : "the " + parts.name.lowercased()
        put(clipboard, parts, onto: pasteTargets(for: id), saying: "Pasted \(what) onto")
    }

    /// Gives files parts of a grade. The file on show takes it as a change like any
    /// other, which Undo takes back; for the rest a notice offers to undo it.
    private func put(_ source: GradeSettings, _ parts: GradeParts, onto targets: [MediaItem], saying verb: String) {
        endInteraction()
        struct Change {
            var item: MediaItem
            var old: GradeSettings
            var new: GradeSettings
            /// The file had no grade of its own yet.
            var wasNew: Bool
        }
        var changes: [Change] = []
        for item in targets {
            let old = currentGrade(of: item)
            let new = old.taking(parts, from: source)
            guard new != old else { continue }
            changes.append(Change(item: item, old: old, new: new, wasNew: grades[item.url.path] == nil))
            if item.id == selectedID {
                change { $0 = new }
            } else {
                grades[item.url.path] = new
            }
        }
        guard changes.contains(where: { $0.item.id != selectedID }) else { return }
        scheduleSave()
        let name = changes.count == 1 ? changes[0].item.name : "\(changes.count) files"
        showToast(ToastMessage(text: "\(verb) \(name)", actionTitle: "Undo", action: { [weak self] in
            guard let self else { return }
            for c in changes {
                // Not a file that has been worked on since.
                guard self.items.contains(where: { $0.id == c.item.id }), self.currentGrade(of: c.item) == c.new else { continue }
                if c.item.id == self.selectedID {
                    self.change { $0 = c.old }
                } else {
                    self.grades[c.item.url.path] = c.wasNew ? nil : c.old
                }
            }
            self.scheduleSave()
        }))
    }

    func resetGrade() {
        change { $0 = GradeSettings().keepingInput(of: $0) }
    }

    // MARK: - Masks

    func addMask(_ shape: MaskShape) {
        guard selectedItem != nil else { return }
        guard grade.masks.count < GradeSettings.maxMasks else {
            alert = AlertMessage(
                title: "Mask limit reached",
                message: "A file can have up to \(GradeSettings.maxMasks) masks. Remove one to add another.")
            return
        }
        let base: String
        switch shape {
        case .radial: base = "Radial"
        case .linear: base = "Gradient"
        case .none: base = "Luminance"
        }
        let count = grade.masks.filter { $0.name.hasPrefix(base) }.count
        var mask = MaskLayer(shape: shape, name: "\(base) \(count + 1)")
        switch shape {
        case .radial:
            mask.radiusX = 0.3
            mask.radiusY = 0.3
        case .linear:
            mask.centerY = 0.35
            mask.radiusX = 0.3
        case .none:
            mask.lumaEnabled = true
            mask.lumaLow = 60
            mask.lumaHigh = 100
        }
        change { $0.masks.append(mask) }
        selectedMaskID = mask.id
        showMaskOverlay = true
    }

    func removeMask(_ id: UUID) {
        change { $0.masks.removeAll { $0.id == id } }
    }

    func updateMask(_ id: UUID, _ body: (inout MaskLayer) -> Void) {
        change { g in
            if let index = g.masks.firstIndex(where: { $0.id == id }) {
                body(&g.masks[index])
            }
        }
    }

    func maskBinding<T: Equatable>(_ id: UUID, _ keyPath: WritableKeyPath<MaskLayer, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { self.grade.masks.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
            set: { value in self.updateMask(id) { $0[keyPath: keyPath] = value } })
    }

    private func pushOverlay() {
        let editing = inspectorTab == .masks && isInspectorInView ? selectedMaskID : nil
        viewer.overlayMask = showMaskOverlay ? editing : nil
        viewer.holdsStill = editing != nil
    }

    // MARK: - LUTs

    /// Shows an Open panel for .cube files and returns the names they were imported under.
    func importLUTPanel() -> [String] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let cube = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cube]
        }
        panel.message = "Choose .cube LUT files"
        guard panel.runModal() == .OK else { return [] }
        return importLUTs(panel.urls)
    }

    @discardableResult
    func importLUTs(_ urls: [URL]) -> [String] {
        var imported: [String] = []
        var failures: [String] = []
        for url in urls {
            do {
                let name = try library.importLUT(from: url)
                lutCache[name] = nil
                imported.append(name)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        lutNames = library.lutNames()
        // A re-imported LUT may already be in use.
        rawConversion = nil
        loadedTechLUT = nil
        loadedLookLUT = nil
        viewer.setTechLUT(nil)
        viewer.setLookLUT(nil)
        syncLUTs()
        if !failures.isEmpty {
            alert = AlertMessage(title: "Some LUTs could not be imported", message: failures.joined(separator: "\n"))
        }
        return imported
    }

    func removeLUT(_ name: String) {
        library.removeLUT(name)
        lutCache[name] = nil
        lutNames = library.lutNames()
        rawConversion = nil
        loadedTechLUT = nil
        loadedLookLUT = nil
        viewer.setTechLUT(nil)
        viewer.setLookLUT(nil)
        syncLUTs()
    }

    func revealLUTFolder() {
        NSWorkspace.shared.open(library.lutFolder)
    }

    private func cube(named name: String) -> CubeLUT? {
        if let cached = lutCache[name] { return cached }
        guard let lut = try? library.loadLUT(name) else { return nil }
        lutCache[name] = lut
        return lut
    }

    /// What tells one conversion LUT from another: the name of the one chosen, and for
    /// a raw file its Picture Control as well, which is a LUT the app makes.
    private func techLUTKey(for input: InputSettings) -> String? {
        let chosen = input.conversion == .lut ? input.conversionLUT : nil
        if input.profile == .nikonRaw {
            return "\u{1}\(input.pictureControl.rawValue)\u{1}\(chosen ?? "")"
        }
        return chosen
    }

    /// The conversion LUT a grade is shown through, if it has one.
    private func techLUT(for input: InputSettings) -> CubeLUT? {
        let chosen = input.conversion == .lut ? input.conversionLUT.flatMap { cube(named: $0) } : nil
        guard input.profile == .nikonRaw else { return chosen }
        let key = techLUTKey(for: input)
        if let made = rawConversion, made.key == key { return made.lut }
        guard let lut = input.rawConversion(chosen: chosen) else { return nil }
        rawConversion = (key, lut)
        return lut
    }

    /// Gives the renderer the LUTs the current grade names, loading them on first use.
    /// While the original of a raw file is on show, those are its Picture Control alone.
    private func syncLUTs() {
        let shown = showOriginal ? grade.original ?? grade : grade
        let tech = techLUTKey(for: shown.input)
        if tech != loadedTechLUT {
            loadedTechLUT = tech
            viewer.setTechLUT(techLUT(for: shown.input))
        }
        let look = shown.look.lut
        if look != loadedLookLUT {
            loadedLookLUT = look
            viewer.setLookLUT(look.flatMap { cube(named: $0) })
        }
    }

    // MARK: - Presets

    func savePreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, selectedItem != nil else { return }
        // Presets carry the look, not the camera settings or anything else that belongs
        // to this one file.
        var stored = grade
        stored.input = InputSettings()
        stored.lens = LensSettings()
        stored.speed = SpeedSettings()
        if let index = presets.firstIndex(where: { $0.name == trimmed }) {
            presets[index].grade = stored
        } else {
            presets.append(Preset(name: trimmed, grade: stored))
            presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        library.save(presets, to: "presets.json")
    }

    /// Onto every selected file.
    func applyPreset(_ preset: Preset) {
        put(preset.grade, .all, onto: selection, saying: "Applied \u{201C}\(preset.name)\u{201D} to")
    }

    func deletePreset(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        library.save(presets, to: "presets.json")
        showToast(ToastMessage(text: "Deleted preset \u{201C}\(preset.name)\u{201D}", actionTitle: "Undo", action: { [weak self] in
            self?.restorePreset(preset)
        }))
    }

    private func restorePreset(_ preset: Preset) {
        guard !presets.contains(where: { $0.id == preset.id }) else { return }
        presets.append(preset)
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        library.save(presets, to: "presets.json")
    }

    // MARK: - Notices

    /// Shows a notice over the viewer. It goes away by itself after a while.
    func showToast(_ message: ToastMessage, for seconds: Double = 6) {
        toastTask?.cancel()
        toast = message
        let id = message.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    func performToastAction() {
        let action = toast?.action
        dismissToast()
        action?()
    }

    private func exportFinished(_ destination: URL) {
        showToast(ToastMessage(
            text: "Exported \(destination.lastPathComponent)", actionTitle: "Show in Finder",
            action: { NSWorkspace.shared.activateFileViewerSelecting([destination]) }), for: 12)
    }

    // MARK: - Export

    /// Asks where to save, then exports the selected file with its grade.
    func runExport() {
        guard let item = selectedItem, exportJob == nil else { return }
        dismissToast()
        let panel = NSSavePanel()
        let baseName = item.url.deletingPathExtension().lastPathComponent + " graded"
        let fileExtension: String
        switch item.kind {
        case .video: fileExtension = videoExport.effectiveContainer.fileExtension
        case .photo: fileExtension = photoFormat.fileExtension
        }
        panel.nameFieldStringValue = baseName + "." + fileExtension
        if let type = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        if destination.standardizedFileURL == item.url.standardizedFileURL {
            alert = AlertMessage(title: "Choose another name", message: "The export cannot replace the original file.")
            return
        }
        switch item.kind {
        case .video: exportVideo(item, to: destination)
        case .photo: exportPhoto(item, to: destination)
        }
    }

    private func exportVideo(_ item: MediaItem, to destination: URL) {
        player.pause()
        let exporter = VideoExporter()
        self.exporter = exporter
        exportJob = ExportJob(name: destination.lastPathComponent, progress: 0)
        let settings = grade
        let tech = techLUT(for: grade.input)
        let look = grade.look.lut.flatMap { cube(named: $0) }
        let options = videoExport
        Task {
            do {
                try await exporter.export(
                    source: item.url, destination: destination, settings: settings,
                    techLUT: tech, lookLUT: look, options: options
                ) { [weak self] fraction in
                    self?.exportJob?.progress = fraction
                }
                exportJob = nil
                exportFinished(destination)
            } catch {
                exportJob = nil
                if case VideoExportError.cancelled = error {
                    // Stopped on request: nothing to report.
                } else {
                    alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
                }
            }
            self.exporter = nil
        }
    }

    func cancelExport() {
        exporter?.cancel()
    }

    private func exportPhoto(_ item: MediaItem, to destination: URL) {
        // Not a picture that is still being decoded for another profile.
        guard shownInput == nil, let photo = viewer.currentPhoto, let renderer = viewer.renderer else { return }
        // The graded picture is exported, whichever is on show: a raw file's original
        // has other LUTs loaded.
        if showOriginal, grade.original != nil {
            showOriginal = false
        }
        var options = FrameOptions(settings: grade)
        // 8-bit formats get a touch of dither against banding; 16-bit TIFF does not need it.
        options.ditherAmplitude = photoFormat == .tiff ? 0 : 1.0 / 255.0
        do {
            let rendered = try renderer.renderImage(source: photo.source, options: options)
            try PhotoExporter.write(
                texture: rendered, to: destination, format: photoFormat, quality: photoQuality, metadataFrom: item.url)
            exportFinished(destination)
        } catch {
            alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
        }
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes grades and camera defaults to disk. Called shortly after each change and at quit.
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        library.save(grades, to: "grades.json")
        library.save(cameraDefaults, to: "cameras.json")
    }

    private func saveSession() {
        let state = SessionState(
            files: items.map { $0.url.path }, selected: selectedItem?.url.path, selectedMask: selectedMaskID)
        library.save(state, to: "session.json")
    }
}
