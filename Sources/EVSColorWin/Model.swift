import EVSColorCore
import EVSColorD3D
import EVSMedia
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
    var isVideo = false
    /// The field of view a GoPro clip was shot in, once the file has been looked at.
    var recordedLens: GoProLens?
    var lensTried = false
    /// How long a clip is, in seconds, once it has been opened.
    var duration: Double?
    var thumbnail: GPUTexture?
    var thumbnailTried = false

    var name: String { url.lastPathComponent }

    /// What this file's input settings are remembered under: its camera, and for a raw
    /// file the camera's raw files.
    var memoryKey: String? {
        camera.map { CameraName.memoryKey(camera: $0, raw: isDevelopable) }
    }
}

/// The two ends of the stretch of a clip that changes speed.
enum SpeedMarker {
    case start, end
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
    /// The clip on show, and the frame of it that is on the graphics card.
    private(set) var player: Player?
    private var frames: VideoTextures?
    private var earlier: VideoTextures?
    private var videoSource: FrameSource?
    /// When the frame on show began, in seconds from the start of the clip.
    private(set) var frameTime: Double?
    /// Which frame of the result is on show while the clip changes speed somewhere.
    private(set) var playedFrame: Double?
    private var wasPlaying = false
    private var echoRequest: [Double] = []
    private(set) var isScrubbing = false
    /// The movie that is being written, and how it is to be written.
    private(set) var exportJob: VideoExportJob?
    private var exportStart = Date()
    var videoExport = VideoExportOptions()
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

    var selectedIsVideo: Bool { selectedItem?.isVideo ?? false }

    /// What the viewer draws: the photo, or the frame of the clip that is on show.
    var source: FrameSource? {
        photo?.source ?? (player != nil ? videoSource : nil)
    }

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
            let isVideo = Model.videoExtensions.contains(kind)
            if isVideo, !Media.isAvailable {
                videos += 1
                continue
            }
            guard isVideo || Model.photoExtensions.contains(kind) else {
                unknown.append(url.lastPathComponent)
                continue
            }
            if let existing = items.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                firstNew = firstNew ?? existing.id
                continue
            }
            var item = MediaItem(url: url)
            item.isVideo = isVideo
            if isVideo {
                // Until the file has said more: some cameras can be told by how they
                // name their files.
                item.camera = CameraName.fromFileName(url.deletingPathExtension().lastPathComponent)
            } else if let file = PhotoLoader.developable(url) {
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
            problem = ("This build of EVS Color has no video",
                       videos == 1 ? "The video was not opened. Photos and raw files are." : "The \(videos) videos were not opened. Photos and raw files are.")
        } else if !unknown.isEmpty {
            problem = ("Not a file EVS Color opens", unknown.joined(separator: "\n"))
        }
        let chosen = preferred.flatMap { wanted in items.first { $0.url.standardizedFileURL == wanted.standardizedFileURL }?.id } ?? firstNew
        // A clip that is being written stays on show until it is done.
        if let chosen, exportJob == nil {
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
        closeVideo()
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
        if items[index].isVideo {
            openVideo(index)
        } else if !develops {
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
        syncSpeed()
        if develops {
            develop(item)
        }
    }

    // MARK: - Video

    /// Opens a clip and starts reading its first frame, and notes what the file says
    /// about the camera.
    private func openVideo(_ index: Int) {
        let item = items[index]
        do {
            let wake = wake
            let opened = try Player(url: item.url) { wake?() }
            player = opened
            isLoading = true
            items[index].duration = opened.duration
            note(opened.info, at: index)
        } catch {
            problem = ("Could not open \(item.name)", "\(error)")
        }
    }

    /// What a clip's file says about the camera and its lens.
    private func note(_ info: MovieInfo, at index: Int) {
        if let named = CameraName.display(make: info.make, model: info.model) {
            items[index].camera = named
        }
        if !items[index].lensTried {
            items[index].lensTried = true
            items[index].recordedLens = GoProFile.lens(of: items[index].url)
        }
    }

    private func closeVideo() {
        if let job = exportJob {
            job.cancel()
        }
        player?.close()
        player = nil
        videoSource = nil
        frameTime = nil
        playedFrame = nil
        wasPlaying = false
        echoRequest = []
        isScrubbing = false
        // The largest textures there are: let go of with the clip.
        frames = nil
        earlier = nil
        renderer.forgetEarlierFrames()
    }

    /// Puts a decoded frame onto the graphics card.
    private func upload(_ frame: MovieFrame, into textures: VideoTextures, info: MovieInfo) -> FrameSource? {
        let written = frame.luma.withUnsafeBytes { luma in
            frame.chroma.withUnsafeBytes { chroma in
                textures.write(luma: luma, lumaRowBytes: frame.width * 2, width: frame.width, height: frame.height,
                               chroma: chroma, chromaRowBytes: frame.chromaWidth * 4, chromaWidth: frame.chromaWidth,
                               chromaHeight: frame.chromaHeight)
            }
        }
        guard written else { return nil }
        return textures.source(rows: info.rows(bitDepth: frame.bitDepth), chromaOffset: info.chromaOffset,
                               quarterTurns: info.quarterTurns, primaries: info.primaries)
    }

    /// Takes the frames whose moment has come from the player and shows the last.
    private func collectFrames() {
        guard let player else { return }
        let arrived = player.advance()
        if let failed = arrived.problem {
            isLoading = false
            problem = ("Could not read \(selectedItem?.name ?? "the clip")", failed)
        }
        for frame in arrived.frames {
            if frame.isShown {
                let textures = frames ?? VideoTextures(device: device)
                frames = textures
                guard let source = upload(frame.frame, into: textures, info: player.info) else {
                    problem = ("The frame could not be shown", "The graphics card has no room for it.")
                    continue
                }
                let first = videoSource == nil
                videoSource = source
                frameTime = frame.frame.time
                isLoading = false
                if first {
                    photoVersion += 1
                }
                touch()
            } else if grade.echo.isOn {
                // From before the frame on show, for its echoes.
                let textures = earlier ?? VideoTextures(device: device)
                earlier = textures
                if let source = upload(frame.frame, into: textures, info: player.info) {
                    try? renderer.keep(source, time: frame.frame.time, echo: grade.echo, current: player.time)
                }
            }
        }
        // Where the clip changes speed, the result has frames of its own: one of the
        // clip's is shown for several of them, and each is drawn, so that dust and
        // grain are new on every one.
        let shown = player.playedFrame
        if shown != playedFrame {
            playedFrame = shown
            touch()
        }
        if player.isPlaying != wasPlaying {
            wasPlaying = player.isPlaying
            // Once the clip stops, an echo may still be missing frames.
            if grade.echo.isOn {
                touch()
            }
        }
        if !arrived.frames.isEmpty || !player.isPlaying {
            syncEcho()
        }
    }

    /// While the clip plays, the frames an echo shows are the ones just played. When it
    /// stands still somewhere new they are read from the file, and the picture is
    /// drawn again with them.
    private func syncEcho() {
        let echo = grade.echo
        guard let player, echo.isOn, !showOriginal, !player.isPlaying, !isScrubbing, !player.isJumping, let frameTime,
              renderer.needsEarlierFrames(for: echo, at: frameTime, frameDuration: player.info.frameDuration) else {
            if !grade.echo.isOn {
                echoRequest = []
            }
            return
        }
        // Not twice for the same frames: a clip may simply not have them.
        let moments = FramePlan.echoTimes(echo, at: frameTime)
        guard moments != echoRequest else { return }
        echoRequest = moments
        player.readEarlierFrames(over: echo.interval * Double(echo.copyCount) + player.info.frameDuration)
    }

    func togglePlay() {
        guard let player, exportJob == nil else { return }
        player.togglePlay()
        wasPlaying = player.isPlaying
        touch()
    }

    /// One frame on or back.
    func stepFrame(_ by: Int) {
        guard let player, exportJob == nil else { return }
        player.step(by)
        wasPlaying = false
    }

    func seek(to seconds: Double) {
        guard exportJob == nil else { return }
        player?.seek(to: seconds)
    }

    func beginScrub() {
        guard let player, !isScrubbing else { return }
        isScrubbing = true
        player.beginScrub()
    }

    func endScrub() {
        guard let player, isScrubbing else { return }
        isScrubbing = false
        player.endScrub()
        wasPlaying = player.isPlaying
        syncEcho()
    }

    // MARK: - Speed

    /// The shortest stretch of a clip that can change speed, in seconds.
    static let shortestStretch = 0.1

    /// The clip's change of speed worked out for its length, or nil when it plays as shot.
    var speedRamp: SpeedRamp? {
        player?.speedRamp
    }

    /// Tells the player how the clip's speed changes.
    private func syncSpeed() {
        guard let player else { return }
        let ramp = SpeedRamp(grade.speed, duration: player.duration)
        if player.speedRamp != ramp {
            player.speedRamp = ramp
        }
    }

    /// Switches the change of speed on or off. Switched on without a stretch to work on,
    /// it gets one: a quarter of the clip, from where the clip is now.
    func setSpeedOn(_ on: Bool) {
        guard let player else { return }
        let length = player.duration, now = player.time
        change { g in
            g.speed.enabled = on
            guard on, length > 0 else { return }
            if g.speed.stops == 0 {
                g.speed.stops = SpeedSettings().stops
            }
            if g.speed.end - g.speed.start < min(Model.shortestStretch, length) || g.speed.start >= length {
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
        guard let player, player.duration > 0 else { return }
        let length = player.duration, gap = min(Model.shortestStretch, length)
        let t = min(max(time ?? player.time, 0), length)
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
        collectFrames()
        advanceExport()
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
        // A GoPro clip opens with the lens it was shot with straightened. The lens is
        // not remembered per camera: a GoPro changes it from clip to clip.
        g.lens = LensSettings(mode: item.recordedLens?.correction ?? .off)
        return g
    }

    /// Small pictures for the list are made one at a time, between other things. True
    /// while there are more to make.
    func makeNextThumbnail() -> Bool {
        guard let index = items.firstIndex(where: { !$0.thumbnailTried }) else { return false }
        items[index].thumbnailTried = true
        let item = items[index]
        if item.isVideo {
            // The first frame of the clip.
            if let movie = try? Movie(url: item.url) {
                items[index].duration = movie.info.duration
                note(movie.info, at: index)
                if let frame = try? movie.nextFrame() {
                    items[index].thumbnail = loader.small(frame.small(maxSide: 192, info: movie.info))
                }
            }
        } else if item.isDevelopable, let small = try? PhotoLoader.developable(item.url)?.thumbnail(maxSize: 192) {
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
        if grade.speed != old.speed {
            syncSpeed()
        }
        if grade.echo != old.echo {
            echoRequest = []
            syncEcho()
        }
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

    /// A name to offer for the exported picture or movie.
    var exportName: String {
        var ending = photoFormat.fileExtension
        if selectedIsVideo {
            // Of the codec that is written, which is another where this PC lacks the one chosen.
            var options = videoExport
            options.codec = exportCodec
            ending = options.effectiveContainer.fileExtension
        }
        return (selectedItem?.url.deletingPathExtension().lastPathComponent ?? "picture") + " graded." + ending
    }

    var canExport: Bool {
        if selectedIsVideo {
            return player != nil && videoSource != nil && exportJob == nil
        }
        return photo != nil && heldInput == nil && !isLoading
    }

    private var writable: [String: Bool] = [:]

    /// Whether this PC can write the clip on show with a codec: 10-bit HEVC needs a
    /// graphics card that encodes it.
    func canWrite(_ codec: MovieWriter.Codec) -> Bool {
        guard let info = player?.info else { return false }
        let width = (info.displayWidth / 2) * 2, height = (info.displayHeight / 2) * 2
        let key = "\(codec.rawValue) \(width) \(height)"
        if let known = writable[key] { return known }
        let can = MovieWriter.canWrite(codec, width: width, height: height)
        writable[key] = can
        return can
    }

    /// The codec the clip on show will be written with: the one chosen, or the next
    /// that this PC can write.
    var exportCodec: MovieWriter.Codec {
        if canWrite(videoExport.codec) { return videoExport.codec }
        return [MovieWriter.Codec.h264, .proRes422HQ, .hevc10].first { canWrite($0) } ?? videoExport.codec
    }

    /// Starts writing the clip on show, graded, as a new movie. It is written bit by
    /// bit from `collect`, and `exportJob` is there for as long as that takes.
    func exportVideo(to destination: URL) {
        guard canExport, let item = selectedItem, let player else { return }
        if destination.standardizedFileURL == item.url.standardizedFileURL {
            problem = ("Choose another name", "The export cannot replace the original file.")
            return
        }
        player.pause()
        wasPlaying = false
        if showOriginal {
            showOriginal = false
        }
        var options = videoExport
        options.codec = exportCodec
        do {
            let wake = wake
            exportJob = try VideoExportJob(source: item.url, destination: destination, settings: grade, techLUT: techLUT(for: grade.input),
                                           lookLUT: grade.look.lut.flatMap { cube(named: $0) }, options: options, device: device) { wake?() }
            exportStart = Date()
            wake?()
        } catch {
            problem = ("Export failed", "\(error)")
        }
    }

    func cancelExport() {
        exportJob?.cancel()
        wake?()
    }

    /// What the last export of a clip came to, for the app's notes.
    private(set) var exportNote: String?

    /// Draws frames of the movie that is being written, for a tenth of a second.
    private func advanceExport() {
        guard let job = exportJob else { return }
        let until = Date().addingTimeInterval(0.1)
        var goesOn = true
        repeat {
            goesOn = job.step()
        } while goesOn && Date() < until
        if goesOn {
            // And again, once the window has had its turn.
            wake?()
            return
        }
        exportJob = nil
        let seconds = Date().timeIntervalSince(exportStart)
        let name = job.destination.lastPathComponent
        switch job.outcome {
        case .finished:
            exportNote = "export: \(name) \(job.width)x\(job.height) \(job.framesWritten) frames with \(job.encoder) in "
                + String(format: "%.2f", seconds) + " s"
            let destination = job.destination
            showToast(Toast(text: "Exported \(name)", actionTitle: "Show", action: {
                Window.reveal(destination)
            }, until: Date()), for: 10)
        case .failed(let text):
            exportNote = "export failed: \(text)"
            problem = ("Export failed", text)
        case .cancelled, nil:
            exportNote = "export cancelled"
            showToast(Toast(text: "Export cancelled", actionTitle: nil, action: nil, until: Date()), for: 4)
        }
    }

    /// Stops a movie that is being written and waits until its file is gone: for when
    /// the app is closed.
    func endExportNow() {
        guard let job = exportJob else { return }
        job.cancel()
        let until = Date().addingTimeInterval(5)
        while job.step(), Date() < until {}
        exportJob = nil
    }

    /// The note of an export that has ended, once.
    func takeExportNote() -> String? {
        defer { exportNote = nil }
        return exportNote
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
