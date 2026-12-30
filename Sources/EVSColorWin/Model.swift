import EVSColorCore
import EVSColorD3D
import Foundation

/// A saved look. Stored as the Mac app stores it, so a library can be carried over.
struct Preset: Codable, Equatable {
    var id = UUID()
    var name: String
    var grade: GradeSettings
}

private struct SessionState: Codable {
    var files: [String] = []
    var selected: String?
    var selectedMask: UUID?
}

/// One open file.
struct MediaItem {
    let id = UUID()
    let url: URL
    /// The camera as the app names it, once the file has said which.
    var camera: String?
    /// A raw file the app develops itself.
    var isDevelopable = false
    /// The Picture Control the camera was set to when it took a raw file.
    var rawControl: PictureControl?
    var thumbnail: GPUTexture?
    var thumbnailTried = false

    var name: String { url.lastPathComponent }

    /// What this file's input settings are remembered under: its camera, and for a raw
    /// file the camera's raw files.
    var memoryKey: String? {
        camera.map { CameraName.memoryKey(camera: $0, raw: isDevelopable) }
    }
}

/// A notice that goes away by itself, with at most one thing to do about it.
struct Toast {
    var text: String
    var actionTitle: String?
    var action: (() -> Void)?
    var until: Date
}

/// What a thread other than the window's has finished, waiting to be taken over.
private final class Inbox<T> {
    private let lock = NSLock()
    private var held: [T] = []

    func put(_ value: T) {
        lock.lock()
        held.append(value)
        lock.unlock()
    }

    func takeAll() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        let all = held
        held = []
        return all
    }
}

/// The app's state: the open files, the grade of the one on show, and what is kept
/// between launches. The window draws this and changes it; nothing else does.
final class Model {
    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "bmp", "heic", "heif", "webp", "nef"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mkv", "avi"]

    let library: Library
    let device: GPUDevice
    let renderer: Renderer
    let loader: PhotoLoader
    /// Wakes the window's thread. Called from other threads.
    var wake: (() -> Void)?

    private(set) var items: [MediaItem] = []
    private(set) var selectedID: UUID?
    /// More files chosen with Ctrl or Shift, for a paste or a preset to go to as well.
    private(set) var alsoSelected: Set<UUID> = []
    private(set) var grade = GradeSettings()
    private(set) var presets: [Preset] = []
    private(set) var lutNames: [String] = []
    private var grades: [String: GradeSettings] = [:]
    private var cameraDefaults: [String: InputSettings] = [:]

    /// The picture on show, decoded.
    private(set) var photo: LoadedPhoto?
    private(set) var isLoading = false
    /// Counts up whenever what the viewer shows has to be drawn anew.
    private(set) var pictureVersion = 0
    /// Counts up when another picture came on show, which is to fit the window again.
    private(set) var photoVersion = 0
    /// While a raw file is developed again for another profile, the input the picture
    /// on screen was made with.
    private var heldInput: InputSettings?

    var mixerBand = MixerBand.red
    /// The mask that is being worked on.
    var selectedMaskID: UUID?
    /// Tints the selected mask's area red in the viewer.
    var showMaskOverlay = true
    var showOriginal = false {
        didSet {
            if showOriginal != oldValue {
                syncLUTs()
                touch()
            }
        }
    }
    var photoFormat = PhotoFormat.jpeg
    var photoQuality = 0.92
    private(set) var toast: Toast?
    /// Something went wrong that the person has to be told: shown once and cleared.
    var problem: (title: String, text: String)?

    private var lutCache: [String: CubeLUT] = [:]
    private var rawConversion: (key: String?, lut: CubeLUT)?
    private var loadedTechLUT: String?
    private var loadedLookLUT: String?
    private var undoStack: [GradeSettings] = []
    private var redoStack: [GradeSettings] = []
    private var interactionStart: GradeSettings?
    private var clipboard: GradeSettings?
    private var isRestoring = false
    private var generation = 0
    private var saveDue: Date?
    private let developed = Inbox<(generation: Int, picture: DevelopedPicture?, model: String)>()

    init(device: GPUDevice, library: Library = Library()) throws {
        self.device = device
        self.library = library
        renderer = try Renderer(device: device)
        loader = PhotoLoader(device: device)
        grades = library.load([String: GradeSettings].self, from: "grades.json") ?? [:]
        presets = library.load([Preset].self, from: "presets.json") ?? []
        cameraDefaults = library.load([String: InputSettings].self, from: "cameras.json") ?? [:]
        // The Nikon D300's Picture Controls, as looks for any picture.
        library.addOnce(PictureControl.libraryLooks.map(\.lutName)) { name in
            PictureControl.libraryLooks.first { $0.lutName == name }?.cube()
        }
        lutNames = library.lutNames()
    }

    /// Opens again what was open when the app was last closed.
    func restoreSession() {
        guard let session = library.load(SessionState.self, from: "session.json") else { return }
        let urls = session.files.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            addFiles(urls, select: session.selected.map { URL(fileURLWithPath: $0) })
        }
    }

    private func touch() {
        pictureVersion += 1
    }

    // MARK: - Files

    var selectedIndex: Int? {
        items.firstIndex { $0.id == selectedID }
    }

    var selectedItem: MediaItem? {
        selectedIndex.map { items[$0] }
    }

    /// Video is not opened on Windows yet: every file is a photo.
    var selectedIsVideo: Bool { false }

    /// The file on show and those chosen with it.
    var selection: [MediaItem] {
        items.filter { $0.id == selectedID || alsoSelected.contains($0.id) }
    }

    func isSelected(_ id: UUID) -> Bool {
        id == selectedID || alsoSelected.contains(id)
    }

    /// Adds photos to the list and LUTs to the library, and shows the first new photo.
    func addFiles(_ urls: [URL], select preferred: URL? = nil) {
        var firstNew: UUID?
        var luts: [URL] = []
        var videos = 0, unknown: [String] = []
        for url in urls {
            let kind = url.pathExtension.lowercased()
            if kind == "cube" {
                luts.append(url)
                continue
            }
            if Model.videoExtensions.contains(kind) {
                videos += 1
                continue
            }
            guard Model.photoExtensions.contains(kind) else {
                unknown.append(url.lastPathComponent)
                continue
            }
            if let existing = items.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                firstNew = firstNew ?? existing.id
                continue
            }
            var item = MediaItem(url: url)
            if let file = PhotoLoader.developable(url) {
                item.isDevelopable = true
                item.camera = CameraName.display(make: file.make, model: file.model)
                item.rawControl = file.settings.pictureControl
            }
            items.append(item)
            firstNew = firstNew ?? item.id
        }
        if !luts.isEmpty {
            let imported = importLUTs(luts)
            if !imported.isEmpty {
                showToast(Toast(text: imported.count == 1 ? "Added the LUT \u{201C}\(imported[0])\u{201D}" : "Added \(imported.count) LUTs",
                                actionTitle: nil, action: nil, until: Date()))
            }
        }
        if videos > 0 {
            problem = ("Videos are not in the Windows version yet",
                       videos == 1 ? "The video was not opened. Photos and raw files are." : "The \(videos) videos were not opened. Photos and raw files are.")
        } else if !unknown.isEmpty {
            problem = ("Not a file EVS Color opens", unknown.joined(separator: "\n"))
        }
        let chosen = preferred.flatMap { wanted in items.first { $0.url.standardizedFileURL == wanted.standardizedFileURL }?.id } ?? firstNew
        if let chosen {
            select(chosen)
        }
        saveSession()
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let wasShown = id == selectedID
        items.remove(at: index)
        alsoSelected.remove(id)
        if wasShown {
            selectedID = nil
            select(items.isEmpty ? nil : items[min(index, items.count - 1)].id, force: true)
        }
        saveSession()
    }

    /// A click on a file in the list: on its own it shows the file, with Ctrl it adds
    /// the file to those chosen or takes it away, with Shift it chooses all up to it.
    func click(_ id: UUID, control: Bool, shift: Bool) {
        guard let shown = selectedID, id != shown else {
            if !control, !shift {
                alsoSelected = []
            }
            return
        }
        if control {
            if alsoSelected.contains(id) {
                alsoSelected.remove(id)
            } else {
                alsoSelected.insert(id)
            }
        } else if shift, let a = items.firstIndex(where: { $0.id == shown }), let b = items.firstIndex(where: { $0.id == id }) {
            alsoSelected = Set(items[min(a, b)...max(a, b)].map(\.id)).subtracting([shown])
        } else {
            select(id)
        }
    }

    func selectAll() {
        guard let shown = selectedID else { return }
        alsoSelected = Set(items.map(\.id)).subtracting([shown])
    }

    /// Steps to the file before or after the one on show.
    func step(_ by: Int) {
        guard let index = selectedIndex else { return }
        let next = min(max(index + by, 0), items.count - 1)
        if next != index {
            select(items[next].id)
        }
    }

    func select(_ id: UUID?, force: Bool = false) {
        guard id != selectedID || force else { return }
        endInteraction()
        alsoSelected = []
        selectedID = id
        undoStack = []
        redoStack = []
        selectedMaskID = nil
        showOriginal = false
        heldInput = nil
        generation += 1
        photo = nil
        photoVersion += 1
        isLoading = false
        defer {
            touch()
            saveSession()
        }
        guard let index = selectedIndex else {
            grade = GradeSettings()
            return
        }

        // A file that is not developed by the app is read at once: the camera it names
        // decides how it opens.
        let stored = grades[items[index].url.path]
        let develops = items[index].isDevelopable && (stored ?? defaultGrade(for: items[index])).input.profile == .nikonRaw
        if !develops {
            read(index)
        }
        let item = items[index]
        var opened = grades[item.url.path] ?? defaultGrade(for: item)
        if opened.input.profile == .nikonRaw, !item.isDevelopable {
            // The raw profile is for files the app develops itself.
            opened.input.profile = .standard
        }
        isRestoring = true
        grade = opened
        isRestoring = false
        syncLUTs()
        if develops {
            develop(item)
        }
    }

    /// Reads a picture the way Windows reads it, and notes the camera it names.
    private func read(_ index: Int) {
        let item = items[index]
        do {
            let loaded = try loader.load(url: item.url)
            photo = loaded
            if item.camera == nil {
                items[index].camera = CameraName.display(make: loaded.make, model: loaded.model)
            }
        } catch {
            photo = nil
            problem = ("Could not open \(item.name)", item.isDevelopable
                ? "Windows cannot read this raw file itself. Choose the profile \u{201C}\(InputProfile.nikonRaw.displayName)\u{201D} to have EVS Color develop it."
                : error.localizedDescription)
        }
        photoVersion += 1
    }

    /// Develops a raw file on another thread; `collect` takes the picture over.
    private func develop(_ item: MediaItem) {
        isLoading = true
        let url = item.url, generation = generation
        let developed = developed, wake = wake
        DispatchQueue.global(qos: .userInitiated).async {
            let file = PhotoLoader.developable(url)
            let picture = file.flatMap { try? $0.develop() }
            developed.put((generation, picture, file?.model ?? ""))
            wake?()
        }
    }

    /// Takes over what other threads have finished. On the window's thread.
    func collect() {
        for result in developed.takeAll() where result.generation == generation {
            isLoading = false
            let keepsView = heldInput != nil
            heldInput = nil
            if let picture = result.picture, let made = loader.photo(from: picture, model: result.model) {
                photo = made
            } else {
                photo = nil
                problem = ("Could not develop \(selectedItem?.name ?? "the file")", "The raw data could not be read.")
            }
            if !keepsView {
                photoVersion += 1
            }
            syncLUTs()
            touch()
        }
    }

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
        return g
    }

    /// Small pictures for the list are made one at a time, between other things. True
    /// while there are more to make.
    func makeNextThumbnail() -> Bool {
        guard let index = items.firstIndex(where: { !$0.thumbnailTried }) else { return false }
        items[index].thumbnailTried = true
        let item = items[index]
        if item.isDevelopable, let small = try? PhotoLoader.developable(item.url)?.thumbnail(maxSize: 192) {
            items[index].thumbnail = loader.small(small)
        } else if let small = loader.small(url: item.url, maxSide: 192) {
            items[index].thumbnail = small.texture
            if item.camera == nil {
                items[index].camera = CameraName.display(make: small.make, model: small.model)
            }
        }
        return items.contains { !$0.thumbnailTried }
    }

    // MARK: - Editing the grade

    /// The grade as the picture on screen is to be drawn with it.
    var shownGrade: GradeSettings {
        guard let heldInput else { return grade }
        var held = grade
        held.input = heldInput
        return held
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasClipboard: Bool { clipboard != nil }

    private func setGrade(_ next: GradeSettings) {
        let old = grade
        grade = next
        gradeDidChange(from: old)
    }

    private func gradeDidChange(from old: GradeSettings) {
        // Going to or from the app's own development of a raw file needs the file read
        // again. Until that is done the picture on screen stays as it was.
        let redevelops = selectedItem != nil && (grade.input.profile == .nikonRaw) != (old.input.profile == .nikonRaw)
        if redevelops, heldInput == nil {
            heldInput = old.input
        }
        if heldInput == nil {
            syncLUTs()
        }
        touch()
        if let id = selectedMaskID, !grade.masks.contains(where: { $0.id == id }) {
            selectedMaskID = nil
        }
        guard let index = selectedIndex else { return }
        let item = items[index]
        grades[item.url.path] = grade
        if grade.input != old.input, let key = item.memoryKey {
            cameraDefaults[key] = grade.input
        }
        if redevelops {
            generation += 1
            if grade.input.profile == .nikonRaw, item.isDevelopable {
                develop(item)
            } else {
                isLoading = false
                heldInput = nil
                read(index)
                syncLUTs()
            }
        }
        scheduleSave()
    }

    func change(_ body: (inout GradeSettings) -> Void) {
        guard selectedItem != nil else { return }
        var next = grade
        body(&next)
        guard next != grade else { return }
        if interactionStart == nil {
            pushUndo(grade)
        }
        setGrade(next)
    }

    var isInteracting: Bool {
        interactionStart != nil
    }

    /// A slider or a handle is being dragged: all of it is one step for Undo.
    func beginInteraction() {
        if interactionStart == nil {
            interactionStart = grade
        }
    }

    func endInteraction() {
        if let start = interactionStart, start != grade {
            pushUndo(start)
        }
        interactionStart = nil
    }

    private func pushUndo(_ state: GradeSettings) {
        undoStack.append(state)
        if undoStack.count > 200 {
            undoStack.removeFirst(undoStack.count - 200)
        }
        redoStack = []
    }

    func undo() {
        endInteraction()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(grade)
        setGrade(previous)
    }

    func redo() {
        endInteraction()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(grade)
        setGrade(next)
    }

    private func currentGrade(of item: MediaItem) -> GradeSettings {
        item.id == selectedID ? grade : grades[item.url.path] ?? defaultGrade(for: item)
    }

    func copyGrade(of id: UUID? = nil) {
        guard let item = items.first(where: { $0.id == id ?? selectedID }) else { return }
        clipboard = currentGrade(of: item)
    }

    /// The files a paste goes to: the selection, or the one file whose own menu asked
    /// for it when that file is not part of the selection.
    func pasteTargets(for id: UUID? = nil) -> [MediaItem] {
        guard let id, id != selectedID, !alsoSelected.contains(id) else { return selection }
        return items.filter { $0.id == id }
    }

    /// Pastes the copied grade, or some parts of it, onto every selected file. The input
    /// and lens sections are never pasted: they belong to the file.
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
            var id: UUID
            var path: String
            var name: String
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
            changes.append(Change(id: item.id, path: item.url.path, name: item.name, old: old, new: new, wasNew: grades[item.url.path] == nil))
            if item.id == selectedID {
                change { $0 = new }
            } else {
                grades[item.url.path] = new
            }
        }
        guard changes.contains(where: { $0.id != selectedID }) else { return }
        scheduleSave()
        let name = changes.count == 1 ? changes[0].name : "\(changes.count) files"
        showToast(Toast(text: "\(verb) \(name)", actionTitle: "Undo", action: { [weak self] in
            guard let self else { return }
            for c in changes {
                // Not a file that has been worked on since.
                guard let item = self.items.first(where: { $0.id == c.id }), self.currentGrade(of: item) == c.new else { continue }
                if c.id == self.selectedID {
                    self.change { $0 = c.old }
                } else {
                    self.grades[c.path] = c.wasNew ? nil : c.old
                }
            }
            self.scheduleSave()
        }, until: Date()))
    }

    func resetGrade() {
        change { $0 = GradeSettings().keepingInput(of: $0) }
    }

    // MARK: - Masks

    var selectedMask: MaskLayer? {
        grade.masks.first { $0.id == selectedMaskID }
    }

    func addMask(_ shape: MaskShape) {
        guard selectedItem != nil else { return }
        guard grade.masks.count < GradeSettings.maxMasks else {
            problem = ("Mask limit reached", "A file can have up to \(GradeSettings.maxMasks) masks. Remove one to add another.")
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

    // MARK: - LUTs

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
        // A LUT imported again may already be in use.
        forgetLoadedLUTs()
        if !failures.isEmpty {
            problem = ("Some LUTs could not be imported", failures.joined(separator: "\n"))
        }
        return imported
    }

    func removeLUT(_ name: String) {
        library.removeLUT(name)
        lutCache[name] = nil
        lutNames = library.lutNames()
        forgetLoadedLUTs()
    }

    private func forgetLoadedLUTs() {
        rawConversion = nil
        loadedTechLUT = nil
        loadedLookLUT = nil
        renderer.setTechLUT(nil)
        renderer.setLookLUT(nil)
        syncLUTs()
        touch()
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

    private func techLUT(for input: InputSettings) -> CubeLUT? {
        let chosen = input.conversion == .lut ? input.conversionLUT.flatMap { cube(named: $0) } : nil
        guard input.profile == .nikonRaw else { return chosen }
        let key = techLUTKey(for: input)
        if let made = rawConversion, made.key == key { return made.lut }
        guard let lut = input.rawConversion(chosen: chosen) else { return nil }
        rawConversion = (key, lut)
        return lut
    }

    /// Gives the renderer the LUTs the grade on show names, loading them on first use.
    /// While the original of a raw file is on show, those are its Picture Control alone.
    private func syncLUTs() {
        let base = shownGrade
        let shown = showOriginal ? base.original ?? base : base
        let tech = techLUTKey(for: shown.input)
        if tech != loadedTechLUT {
            loadedTechLUT = tech
            renderer.setTechLUT(techLUT(for: shown.input))
        }
        let look = shown.look.lut
        if look != loadedLookLUT {
            loadedLookLUT = look
            renderer.setLookLUT(look.flatMap { cube(named: $0) })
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
        showToast(Toast(text: "Saved the preset \u{201C}\(trimmed)\u{201D}", actionTitle: nil, action: nil, until: Date()))
    }

    /// Onto every selected file.
    func applyPreset(_ preset: Preset) {
        put(preset.grade, .all, onto: selection, saying: "Applied \u{201C}\(preset.name)\u{201D} to")
    }

    func deletePreset(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        library.save(presets, to: "presets.json")
        showToast(Toast(text: "Deleted preset \u{201C}\(preset.name)\u{201D}", actionTitle: "Undo", action: { [weak self] in
            guard let self, !self.presets.contains(where: { $0.id == preset.id }) else { return }
            self.presets.append(preset)
            self.presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.library.save(self.presets, to: "presets.json")
        }, until: Date()))
    }

    // MARK: - Notices

    func showToast(_ message: Toast, for seconds: Double = 6) {
        var shown = message
        shown.until = Date().addingTimeInterval(seconds)
        toast = shown
    }

    func dismissToast() {
        toast = nil
    }

    func performToastAction() {
        let action = toast?.action
        toast = nil
        action?()
    }

    // MARK: - Export

    /// A name to offer for the exported picture.
    var exportName: String {
        (selectedItem?.url.deletingPathExtension().lastPathComponent ?? "picture") + " graded." + photoFormat.fileExtension
    }

    var canExport: Bool {
        photo != nil && heldInput == nil && !isLoading
    }

    /// Writes the picture on show, graded, at its full size.
    func export(to destination: URL) {
        guard canExport, let item = selectedItem, let photo else { return }
        if destination.standardizedFileURL == item.url.standardizedFileURL {
            problem = ("Choose another name", "The export cannot replace the original file.")
            return
        }
        // The graded picture is exported, whichever is on show: a raw file's original
        // has other LUTs loaded.
        if showOriginal {
            showOriginal = false
        }
        var options = FrameOptions(settings: grade)
        // 8-bit formats get a touch of dither against banding; 16-bit TIFF does not need it.
        options.ditherAmplitude = photoFormat == .tiff ? 0 : 1.0 / 255.0
        do {
            let rendered = try renderer.renderImage(source: photo.source, options: options)
            try PhotoExporter.write(texture: rendered, to: destination, format: photoFormat, quality: photoQuality)
            showToast(Toast(text: "Exported \(destination.lastPathComponent)", actionTitle: "Show", action: {
                Window.reveal(destination)
            }, until: Date()), for: 10)
        } catch {
            problem = ("Export failed", error.localizedDescription)
        }
    }

    // MARK: - Keeping things

    private func scheduleSave() {
        saveDue = Date().addingTimeInterval(0.6)
    }

    /// Called now and then: writes what has changed once it has been still for a moment.
    func saveIfDue() {
        if let due = saveDue, due <= Date() {
            saveNow()
        }
    }

    var hasUnsavedChanges: Bool { saveDue != nil }

    func saveNow() {
        saveDue = nil
        library.save(grades, to: "grades.json")
        library.save(cameraDefaults, to: "cameras.json")
    }

    private func saveSession() {
        let state = SessionState(files: items.map(\.url.path), selected: selectedItem?.url.path, selectedMask: nil)
        library.save(state, to: "session.json")
    }
}
