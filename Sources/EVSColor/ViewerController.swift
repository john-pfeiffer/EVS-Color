import AppKit
import AVFoundation
import EVSColorCore
import EVSColorRender
import MetalKit
import SwiftUI
import os

private let viewerLog = Logger(subsystem: "com.evs.color", category: "viewer")

private func describe(_ size: CGSize) -> String {
    "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
}

/// Where the picture sits inside the viewer, in points with the origin at the top-left.
struct ViewerLayout: Equatable {
    var viewSize: CGSize = .zero
    var imageRect: CGRect = .zero
    var hasImage = false
    var isFit = true
    /// Screen pixels per image pixel, as a percentage.
    var zoomPercent = 100
}

/// Something on the picture that can be dragged.
enum ViewerHandle: Equatable {
    case mask(MaskHandle)
    /// The still point of a zoom or spin blur.
    case blurCenter
}

final class HistogramModel: ObservableObject {
    @Published var histogram = Histogram.empty
}

/// Owns the renderer and draws the current photo or video frame into the viewer.
///
/// Slider changes land here directly (`settings`) and are drawn on the next display
/// refresh; nothing waits for SwiftUI.
@MainActor
final class ViewerController: NSObject, ObservableObject, MTKViewDelegate {
    @Published private(set) var layout = ViewerLayout()
    @Published private(set) var failure: String?
    /// The handle under the pointer and the one being dragged; the overlay highlights
    /// them.
    @Published private(set) var hoveredHandle: ViewerHandle?
    @Published private(set) var draggedHandle: ViewerHandle?
    let histogram = HistogramModel()
    /// True while a dialog is open over the window; the picture then leaves the Tab order.
    var isBehindModal = false

    private(set) var renderer: Renderer?
    private var cache: PixelBufferTextureCache?
    private var photoLoader: PhotoLoader?
    private var blank: MTLTexture?
    private weak var view: MTKView?
    private var presentsNow = false
    /// True while the drawing surface is held at the size the window is heading for,
    /// during a full-screen transition.
    private var holdsTransitionSize = false
    /// Sizes are written to the log until this time, around a transition.
    private var logsSizesUntil: CFTimeInterval = 0
    weak var model: AppModel?
    weak var player: PlayerController?

    private enum Content {
        case none
        case photo(LoadedPhoto)
        case video
    }

    private var content = Content.none
    private var currentBuffer: CVPixelBuffer?
    private var dirty = true
    /// When the frame on screen begins, in seconds from the start of the clip.
    private var frameTime: Double?
    /// Which frame of the result is on screen, while the clip changes speed somewhere.
    private var playedFrame: Double?
    private var wasPlaying = false
    /// The moments whose frames were last asked for, and the work of reading them.
    private var echoRequest: [Double] = []
    private var echoTask: Task<Void, Never>?
    private var lastHistogramTime: CFTimeInterval = 0
    private var histogramPending = false

    var settings = GradeSettings() {
        didSet {
            dirty = true
            if settingsChangedAt == nil {
                settingsChangedAt = CACurrentMediaTime()
            }
        }
    }

    /// When the oldest setting change not yet drawn was made.
    private var settingsChangedAt: CFTimeInterval?

    /// Slow or fast motion over a stretch of the clip. What moves by itself in the picture
    /// then goes by the clock, as it will in the exported file.
    var speedRamp: SpeedRamp? {
        didSet { dirty = dirty || speedRamp != oldValue }
    }

    /// In focus mode a fitted picture goes right to the edges of the screen; in a
    /// window it keeps a margin from the panels around it.
    var fillsView = false {
        didSet { dirty = true }
    }

    var bypass = false {
        didSet { dirty = true }
    }

    var overlayMask: UUID? {
        didSet { dirty = true }
    }

    /// Camera shake rests while a mask is worked on, so the picture stays under its handles.
    var holdsStill = false {
        didSet { dirty = dirty || holdsStill != oldValue }
    }

    // Zoom state. `scale` is drawable pixels per image pixel; `center` is the image
    // position (0…1) shown in the middle of the view.
    private var isFit = true
    private var scale: Double = 1
    private var center = CGPoint(x: 0.5, y: 0.5)
    private var imageWidth: Double = 0
    private var imageHeight: Double = 0
    private var targetWidth: Double = 0
    private var targetHeight: Double = 0
    private var grabOffset = CGSize.zero

    /// The neutral surround of the picture: #0B0B0B on screen, darker than the panels
    /// around it. The view is tagged sRGB for photos and Rec.709 for video, and the two
    /// curves differ near black, so the same grey is a different value under each.
    private enum Surround {
        static let srgb = 11.0 / 255.0
        static let rec709: Double = {
            let linear = srgb <= 0.04045 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
            return linear < 0.018 ? 4.5 * linear : 1.099 * pow(linear, 0.45) - 0.099
        }()
    }

    private var isTaggedSRGB = false

    private var surround: Double {
        isTaggedSRGB ? Surround.srgb : Surround.rec709
    }

    private func tag(sRGB: Bool) {
        isTaggedSRGB = sRGB
        view?.colorspace = CGColorSpace(name: sRGB ? CGColorSpace.sRGB : CGColorSpace.itur_709)
        view?.clearColor = MTLClearColor(red: surround, green: surround, blue: surround, alpha: 1)
        dirty = true
    }

    override init() {
        super.init()
        do {
            let renderer = try Renderer()
            self.renderer = renderer
            cache = try PixelBufferTextureCache(device: renderer.device)
            photoLoader = PhotoLoader(device: renderer.device)
            blank = try renderer.makeSourceTexture(width: 1, height: 1, rgba: [0, 0, 0, 1])
            renderer.onHistogram = { [weak self] histogram in
                self?.histogram.histogram = histogram
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    func attach(_ view: MTKView) {
        self.view = view
        view.device = renderer?.device
        view.delegate = self
        view.colorPixelFormat = .bgr10a2Unorm
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        // The display link runs all the time, but `draw` returns at once unless there
        // is a new frame or a changed setting, so an idle viewer costs nothing.
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = NSScreen.main?.maximumFramesPerSecond ?? 60
        tag(sRGB: isTaggedSRGB)
    }

    /// The window the viewer is in.
    var window: NSWindow? {
        view?.window
    }

    // MARK: - Content

    var currentPhoto: LoadedPhoto? {
        if case .photo(let photo) = content { return photo }
        return nil
    }

    func showNothing() {
        content = .none
        forgetFrames()
        resetZoom()
    }

    /// Decodes a photo away from the main thread. With `develop`, a raw file the app
    /// develops itself comes back as the light of its scene.
    func decodePhoto(_ url: URL, develop: Bool = false) async throws -> LoadedPhoto {
        guard let loader = photoLoader else { throw RendererError.noDevice }
        return try await Task.detached(priority: .userInitiated) {
            try loader.load(url: url, develop: develop)
        }.value
    }

    /// `keepingView` is for the same photo decoded another way: zoom and position stay.
    func show(photo: LoadedPhoto, keepingView: Bool = false) {
        content = .photo(photo)
        forgetFrames()
        // Photos are sRGB; video is Rec.709. The layer's tag tells macOS which.
        tag(sRGB: true)
        if keepingView {
            dirty = true
        } else {
            resetZoom()
        }
    }

    func showVideo() {
        content = .video
        forgetFrames()
        tag(sRGB: false)
        resetZoom()
    }

    /// Nothing of the clip that was open may show up in the next one.
    private func forgetFrames() {
        currentBuffer = nil
        frameTime = nil
        playedFrame = nil
        cancelEarlierFrames()
        renderer?.forgetEarlierFrames()
    }

    func setTechLUT(_ lut: CubeLUT?) {
        renderer?.setTechLUT(lut)
        dirty = true
    }

    func setLookLUT(_ lut: CubeLUT?) {
        renderer?.setLookLUT(lut)
        dirty = true
    }

    // MARK: - Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        dirty = true
        if CACurrentMediaTime() < logsSizesUntil {
            viewerLog.debug("surface becomes \(describe(size), privacy: .public), view \(describe(view.bounds.size), privacy: .public)")
        }
    }

    /// Draws a frame and has it on screen with the window's current layout, instead of
    /// at the display's next refresh. For the moments when macOS takes a picture of the
    /// window to animate, going into and out of full screen: a frame drawn for the old
    /// layout would be stretched to the new one for the length of the transition.
    ///
    /// `destination` is the size the window is on its way to. macOS stretches its
    /// picture of the window to that shape, so the frame is drawn on a surface the size
    /// the picture's area will have then: what is animated already has its final shape,
    /// and nothing settles when the window arrives.
    func drawNow(windowWillBe destination: CGSize? = nil) {
        guard let view, let layer = view.layer as? CAMetalLayer else { return }
        if let destination, let window = view.window {
            // What surrounds the picture keeps its size while the window changes.
            let aroundWidth = window.frame.width - view.bounds.width
            let aroundHeight = window.frame.height - view.bounds.height
            let width = destination.width - aroundWidth
            let height = destination.height - aroundHeight
            logsSizesUntil = CACurrentMediaTime() + 6
            if aroundWidth > -0.5, aroundHeight > -0.5, width >= 1, height >= 1 {
                let scale = window.backingScaleFactor
                let size = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
                holdsTransitionSize = true
                view.autoResizeDrawable = false
                if view.drawableSize != size {
                    view.drawableSize = size
                }
            }
            let held = holdsTransitionSize
            viewerLog.debug("transition draw: window \(describe(window.frame.size), privacy: .public) heading for \(describe(destination), privacy: .public), view \(describe(view.bounds.size), privacy: .public), surface \(describe(view.drawableSize), privacy: .public), held \(held, privacy: .public)")
        }
        dirty = true
        presentsNow = true
        layer.presentsWithTransaction = true
        view.draw()
        DispatchQueue.main.async { [weak self, weak layer] in
            layer?.presentsWithTransaction = false
            self?.presentsNow = false
        }
    }

    /// The transition is over: the surface follows the view's own size again.
    func endTransition() {
        holdsTransitionSize = false
        dirty = true
        guard let view else { return }
        view.autoResizeDrawable = true
        viewerLog.debug("transition ended: window \(describe(view.window?.frame.size ?? .zero), privacy: .public), view \(describe(view.bounds.size), privacy: .public), surface \(describe(view.drawableSize), privacy: .public)")
    }

    /// Outside a transition the surface is as large as the view. MTKView sees to that
    /// when the view changes size; this catches a size left over from a transition,
    /// whatever order macOS reported the end of it in.
    private func syncDrawableSize(_ view: MTKView) {
        guard !holdsTransitionSize, let window = view.window else { return }
        let scale = window.backingScaleFactor
        let wanted = CGSize(
            width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
        guard wanted.width >= 1, wanted.height >= 1 else { return }
        let current = view.drawableSize
        guard abs(current.width - wanted.width) > 1 || abs(current.height - wanted.height) > 1 else { return }
        view.drawableSize = wanted
        dirty = true
        viewerLog.debug("surface corrected from \(describe(current), privacy: .public) to \(describe(wanted), privacy: .public)")
    }

    func draw(in view: MTKView) {
        guard let renderer, let blank else { return }
        syncDrawableSize(view)
        let now = CACurrentMediaTime()

        var newFrame = false
        if case .video = content, let output = player?.videoOutput {
            let time = output.itemTime(forHostTime: now)
            var began = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &began) {
                currentBuffer = buffer
                // The frame's own time, so that it looks here as it will in the export.
                frameTime = began.seconds.isFinite ? began.seconds : time.seconds.isFinite ? time.seconds : 0
                newFrame = true
            }
            // Once the clip stops, an echo may still be missing frames from before it started.
            if let player, player.isPlaying != wasPlaying {
                wasPlaying = player.isPlaying
                dirty = dirty || settings.echo.isOn
            }
            // Where the clip changes speed, the result has frames of its own: one of the
            // clip's is shown for several of them, or passed over. Each is drawn, so that
            // dust and grain are new on every one, and a paused frame is drawn as the
            // first of the result's frames that shows it.
            var shown: Double?
            if let ramp = speedRamp, let player {
                let at: Double = player.isPlaying && time.seconds.isFinite ? time.seconds : frameTime ?? 0
                let clock: Double = ramp.playedTime(forClip: max(at, 0))
                shown = (clock * max(player.frameRate, 1) - 1e-6).rounded(.up)
            }
            if shown != playedFrame {
                playedFrame = shown
                dirty = true
            }
        }
        if histogramPending, now - lastHistogramTime > 0.1 {
            dirty = true
        }
        guard dirty || newFrame else { return }
        guard let drawable = view.currentDrawable,
              let commandBuffer = renderer.commandQueue.makeCommandBuffer() else { return }
        let target = drawable.texture
        targetWidth = Double(target.width)
        targetHeight = Double(target.height)

        // With nothing to show, a one-pixel source placed off screen leaves only the background.
        var source = FrameSource(pixels: .rgb(blank), storedWidth: 1, storedHeight: 1)
        var transform = ViewTransform(scale: 1, originX: -16, originY: -16)
        var keepAlive: Any?
        var hasImage = false
        switch content {
        case .none:
            break
        case .photo(let photo):
            source = photo.source
            hasImage = true
        case .video:
            if let buffer = currentBuffer,
               let made = cache?.makeSource(from: buffer, quarterTurns: player?.quarterTurns ?? 0) {
                source = made.source
                keepAlive = (made.keepAlive, buffer)
                hasImage = true
            }
        }
        if hasImage {
            imageWidth = Double(source.displayWidth)
            imageHeight = Double(source.displayHeight)
            transform = currentTransform()
        } else {
            imageWidth = 0
            imageHeight = 0
        }
        publishLayout(view: view, transform: transform, hasImage: hasImage)

        var options = FrameOptions(settings: settings)
        if bypass, let original = settings.original {
            // A developed raw file is light, not a picture: its original is what the
            // camera would have made of it.
            options.settings = original
        } else {
            options.bypass = bypass
        }
        options.overlayMask = bypass ? nil : overlayMask
        options.holdStill = holdsStill
        if case .video = content {
            options.time = frameTime ?? 0
            if let playedFrame, let player {
                options.played = playedFrame / max(player.frameRate, 1)
            }
        }
        options.ditherAmplitude = 1.0 / 1023.0
        options.background = Float(surround)
        if hasImage {
            if now - lastHistogramTime > 0.1 {
                options.wantsHistogram = true
                lastHistogramTime = now
                histogramPending = false
            } else {
                histogramPending = true
            }
        }

        do {
            try renderer.encode(commandBuffer: commandBuffer, source: source, options: options, view: transform, target: target)
        } catch {
            failure = error.localizedDescription
            return
        }
        if let keepAlive {
            // The frame's textures must outlive the GPU's use of them.
            commandBuffer.addCompletedHandler { _ in
                withExtendedLifetime(keepAlive) {}
            }
        }
        if presentsNow {
            // On screen together with the layout around it, not a refresh later.
            commandBuffer.commit()
            commandBuffer.waitUntilScheduled()
            drawable.present()
        } else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
        // A frame that was handed a surface of the old size is drawn again at the new one.
        let surface = view.drawableSize
        dirty = !holdsTransitionSize
            && (abs(Double(surface.width) - targetWidth) > 1 || abs(Double(surface.height) - targetHeight) > 1)
        let finished = CACurrentMediaTime()
        InteractionMeter.shared.noteFrame(preparing: finished - now, waited: settingsChangedAt.map { finished - $0 })
        settingsChangedAt = nil
        if hasImage {
            InteractionMeter.shared.notePicture()
            readEarlierFrames()
        }
    }

    // MARK: - Echo

    private func cancelEarlierFrames() {
        echoTask?.cancel()
        echoTask = nil
        echoRequest = []
    }

    /// While the clip plays, the frames an echo shows are the ones just played. When it
    /// stands still somewhere new they are read from the file, and the picture is drawn
    /// again with them.
    private func readEarlierFrames() {
        let echo = settings.echo
        guard case .video = content, !bypass, let renderer, let player, !player.isPlaying,
              let asset = player.asset, let time = frameTime,
              renderer.needsEarlierFrames(for: echo, at: time, frameDuration: 1 / max(player.frameRate, 1)) else {
            cancelEarlierFrames()
            return
        }
        let moments = Renderer.echoTimes(echo, at: time)
        guard moments != echoRequest else { return }
        cancelEarlierFrames()
        echoRequest = moments
        let frameDuration = 1 / max(player.frameRate, 1)
        echoTask = Task { [weak self] in
            // Not for every stop on the way while the timeline is being dragged.
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            let reading = Task.detached(priority: .userInitiated) {
                try await EarlierFrames.read(from: asset, at: moments, frameDuration: frameDuration)
            }
            let frames = await withTaskCancellationHandler {
                (try? await reading.value) ?? []
            } onCancel: {
                reading.cancel()
            }
            guard !Task.isCancelled, let self, self.echoRequest == moments else { return }
            self.keep(frames, echo: echo, shown: time)
        }
    }

    private func keep(_ frames: [EarlierFrames.Frame], echo: EchoSettings, shown: Double) {
        guard !frames.isEmpty, let renderer, let cache,
              let commandBuffer = renderer.commandQueue.makeCommandBuffer() else { return }
        var keepAlive: [Any] = []
        for frame in frames {
            guard let made = cache.makeSource(from: frame.buffer, quarterTurns: player?.quarterTurns ?? 0) else { continue }
            keepAlive.append((made.keepAlive, frame.buffer))
            do {
                try renderer.keep(made.source, time: frame.time, echo: echo, current: shown, commandBuffer: commandBuffer)
            } catch {
                viewerLog.error("earlier frame not kept: \(error.localizedDescription, privacy: .public)")
            }
        }
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(keepAlive) {}
        }
        commandBuffer.commit()
        viewerLog.debug("echo: \(frames.count, privacy: .public) earlier frames read for \(shown, privacy: .public) s")
        dirty = true
    }

    private func fitScale() -> Double {
        guard imageWidth > 0, imageHeight > 0, targetWidth > 0, targetHeight > 0 else { return 1 }
        return ViewTransform.fit(
            imageWidth: Int(imageWidth), imageHeight: Int(imageHeight),
            targetWidth: targetWidth, targetHeight: targetHeight, padding: fillsView ? 0 : 24).scale
    }

    private func currentTransform() -> ViewTransform {
        if isFit {
            scale = fitScale()
            center = CGPoint(x: 0.5, y: 0.5)
        }
        return ViewTransform(
            scale: scale,
            originX: targetWidth / 2 - Double(center.x) * imageWidth * scale,
            originY: targetHeight / 2 - Double(center.y) * imageHeight * scale)
    }

    private func publishLayout(view: MTKView, transform: ViewTransform, hasImage: Bool) {
        let size = view.bounds.size
        // Drawable pixels per point, each way: they differ only while the surface is
        // held at a transition's size.
        let across = size.width > 0 ? targetWidth / Double(size.width) : 2
        let down = size.height > 0 ? targetHeight / Double(size.height) : across
        var next = ViewerLayout()
        next.viewSize = size
        next.hasImage = hasImage
        next.isFit = isFit
        if hasImage, across > 0, down > 0 {
            next.imageRect = CGRect(
                x: transform.originX / across, y: transform.originY / down,
                width: imageWidth * transform.scale / across, height: imageHeight * transform.scale / down)
            next.zoomPercent = Int((transform.scale * 100).rounded())
        }
        if next != layout {
            layout = next
        }
    }

    // MARK: - Zoom and pan

    private func resetZoom() {
        isFit = true
        center = CGPoint(x: 0.5, y: 0.5)
        dirty = true
    }

    private var backingScale: Double {
        let width = Double(layout.viewSize.width)
        return width > 0 && targetWidth > 0 ? targetWidth / width : 2
    }

    func zoomToFit() {
        resetZoom()
    }

    /// One image pixel per screen pixel.
    func zoomToActualSize(around point: CGPoint? = nil) {
        guard layout.hasImage else { return }
        setScale(1, around: point)
    }

    func zoom(by factor: Double, around point: CGPoint? = nil) {
        guard layout.hasImage, factor.isFinite, factor > 0 else { return }
        setScale(scale * factor, around: point)
    }

    func toggleZoom(at point: CGPoint) {
        if isFit {
            zoomToActualSize(around: point)
        } else {
            zoomToFit()
        }
    }

    /// Changes the zoom, keeping the image position under `point` (in view points) still.
    private func setScale(_ requested: Double, around point: CGPoint?) {
        guard imageWidth > 0, imageHeight > 0 else { return }
        let fit = fitScale()
        let newScale = min(max(requested, min(fit, 1) * 0.25), 32)
        let backing = backingScale
        let px = point.map { Double($0.x) * backing } ?? targetWidth / 2
        let py = point.map { Double($0.y) * backing } ?? targetHeight / 2
        let originX = targetWidth / 2 - Double(center.x) * imageWidth * scale
        let originY = targetHeight / 2 - Double(center.y) * imageHeight * scale
        let u = (px - originX) / (imageWidth * scale)
        let v = (py - originY) / (imageHeight * scale)
        let newOriginX = px - u * imageWidth * newScale
        let newOriginY = py - v * imageHeight * newScale
        center = CGPoint(
            x: (targetWidth / 2 - newOriginX) / (imageWidth * newScale),
            y: (targetHeight / 2 - newOriginY) / (imageHeight * newScale))
        scale = newScale
        isFit = false
        clampCenter()
        dirty = true
    }

    /// Moves the picture by a distance in view points.
    func pan(by delta: CGSize) {
        guard layout.hasImage, imageWidth > 0, imageHeight > 0, !isFit else { return }
        let backing = backingScale
        center.x -= CGFloat(Double(delta.width) * backing / (imageWidth * scale))
        center.y -= CGFloat(Double(delta.height) * backing / (imageHeight * scale))
        clampCenter()
        dirty = true
    }

    private func clampCenter() {
        center.x = min(max(center.x, 0), 1)
        center.y = min(max(center.y, 0), 1)
    }

    // MARK: - Handles

    var imageAspect: Double {
        imageWidth > 0 && imageHeight > 0 ? imageWidth / imageHeight : 16.0 / 9.0
    }

    /// View position (points) of a normalised image position.
    func viewPoint(_ p: MaskPoint) -> CGPoint {
        let r = layout.imageRect
        return CGPoint(x: r.minX + CGFloat(p.x) * r.width, y: r.minY + CGFloat(p.y) * r.height)
    }

    private func imagePoint(_ p: CGPoint) -> MaskPoint? {
        let r = layout.imageRect
        guard r.width > 0, r.height > 0 else { return nil }
        return MaskPoint(x: Double((p.x - r.minX) / r.width), y: Double((p.y - r.minY) / r.height))
    }

    /// The handles on the picture: those of the selected mask, or the centre of a blur,
    /// depending on the page that is open.
    var handles: [(handle: ViewerHandle, point: MaskPoint)] {
        guard layout.hasImage, let model, !model.showOriginal else { return [] }
        if let mask = model.editableMask {
            return MaskGeometry.handles(for: mask, aspect: imageAspect).map { (.mask($0.handle), $0.point) }
        }
        if let center = model.editableBlurCenter {
            return [(.blurCenter, center)]
        }
        return []
    }

    /// The handle under a view position, if any.
    func handle(at p: CGPoint) -> ViewerHandle? {
        var best: ViewerHandle?
        var bestDistance = CGFloat(14)
        for entry in handles {
            let position = viewPoint(entry.point)
            let distance = hypot(position.x - p.x, position.y - p.y)
            if distance <= bestDistance {
                best = entry.handle
                bestDistance = distance
            }
        }
        return best
    }

    /// Tells the viewer where the pointer is (nil when it has left), for the hover highlight.
    func pointerMoved(to p: CGPoint?) {
        let under = p.flatMap { self.handle(at: $0) }
        if under != hoveredHandle {
            hoveredHandle = under
        }
    }

    func beginDrag(_ handle: ViewerHandle, at p: CGPoint) {
        grabOffset = .zero
        draggedHandle = handle
        if let entry = handles.first(where: { $0.handle == handle }) {
            let position = viewPoint(entry.point)
            grabOffset = CGSize(width: position.x - p.x, height: position.y - p.y)
        }
        model?.beginInteraction()
    }

    func drag(_ handle: ViewerHandle, to p: CGPoint) {
        guard let model else { return }
        let adjusted = CGPoint(x: p.x + grabOffset.width, y: p.y + grabOffset.height)
        guard let point = imagePoint(adjusted) else { return }
        switch handle {
        case .mask(let part):
            guard let id = model.selectedMaskID else { return }
            let aspect = imageAspect
            model.updateMask(id) { mask in
                MaskGeometry.move(&mask, handle: part, to: point, aspect: aspect)
            }
        case .blurCenter:
            model.change {
                $0.blur.centerX = min(max(point.x, 0), 1)
                $0.blur.centerY = min(max(point.y, 0), 1)
            }
        }
    }

    func endDrag() {
        draggedHandle = nil
        model?.endInteraction()
    }
}

/// The Metal view, plus the mouse and trackpad handling for zoom, pan and handles.
final class ViewerMTKView: MTKView {
    weak var controller: ViewerController?
    private var dragHandle: ViewerHandle?
    private var isPanning = false
    private var lastDrag = CGPoint.zero
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    /// Tab skips the picture while a dialog is open over it.
    override var canBecomeKeyView: Bool {
        super.canBecomeKeyView && controller?.isBehindModal != true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The picture starts with keyboard focus, so with keyboard navigation on, Space
    /// plays the clip until Tab moves focus to a control.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    /// Event position in points with the origin at the top-left, like the overlays use.
    private func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = location(event)
        lastDrag = p
        if let handle = controller?.handle(at: p) {
            dragHandle = handle
            controller?.beginDrag(handle, at: p)
            NSCursor.closedHand.set()
        } else if event.clickCount == 2 {
            controller?.toggleZoom(at: p)
        } else {
            isPanning = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = location(event)
        if let handle = dragHandle {
            controller?.drag(handle, to: p)
        } else if isPanning {
            controller?.pan(by: CGSize(width: p.x - lastDrag.x, height: p.y - lastDrag.y))
        }
        lastDrag = p
    }

    override func mouseUp(with event: NSEvent) {
        if dragHandle != nil {
            controller?.endDrag()
        }
        dragHandle = nil
        isPanning = false
        updateHover(at: location(event))
    }

    // The pointer shows what a click would do: an open hand over a handle, a
    // closed one while it is held.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: location(event))
    }

    override func mouseExited(with event: NSEvent) {
        controller?.pointerMoved(to: nil)
        NSCursor.arrow.set()
    }

    private func updateHover(at p: CGPoint) {
        let inside = p.x >= 0 && p.y >= 0 && p.x <= bounds.width && p.y <= bounds.height
        controller?.pointerMoved(to: inside ? p : nil)
        if dragHandle != nil {
            NSCursor.closedHand.set()
        } else if controller?.hoveredHandle != nil {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let p = location(event)
        let precise = event.hasPreciseScrollingDeltas
        let wantsZoom = !precise || event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        if wantsZoom {
            // A mouse wheel zooms; so does a trackpad scroll with Command or Option held.
            let amount = Double(event.scrollingDeltaY) * (precise ? 1 : 8)
            controller?.zoom(by: pow(1.004, amount), around: p)
        } else {
            controller?.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        }
    }

    override func magnify(with event: NSEvent) {
        controller?.zoom(by: 1 + Double(event.magnification), around: location(event))
    }
}

struct ViewerView: NSViewRepresentable {
    let controller: ViewerController

    func makeNSView(context: Context) -> ViewerMTKView {
        let view = ViewerMTKView(frame: .zero, device: controller.renderer?.device)
        view.controller = controller
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: ViewerMTKView, context: Context) {}
}
