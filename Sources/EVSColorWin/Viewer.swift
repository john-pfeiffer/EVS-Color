import EVSColorCore
import EVSColorD3D
import Foundation

/// The picture in the middle of the window: drawn with the grade by the renderer into a
/// texture of the size it has on screen, which the window then shows.
final class Viewer {
    private let model: Model
    private var target: GPUTexture?
    private var drawnPicture = -1
    private var drawnPhoto = -1
    private var drawnTransform: ViewTransform?
    private var drawnOriginal = false
    private var drawnOverlay: UUID?
    private var drawnStill = false

    /// How the picture lies in the viewer, in pixels of its texture.
    private var transform = ViewTransform.identity
    /// The picture is kept fitted to the viewer, whatever size that has.
    private(set) var fits = true
    private(set) var histogram = Histogram.empty
    /// Seconds the last drawing of the picture took, for the record.
    private(set) var lastRenderTime = 0.0

    /// Pixels around a fitted picture.
    /// Room around a picture that is shown whole.
    private var padding: Double { fillsView ? 0 : 16 }
    /// The picture reaches the edges of the view: nothing else is on screen.
    var fillsView = false
    private static let surround = Float(11.0 / 255.0)

    init(model: Model) {
        self.model = model
        model.renderer.onHistogram = { [weak self] found in
            self?.histogram = found
        }
    }

    /// Pixels of the screen for one of the picture.
    var scale: Double {
        transform.scale
    }

    var zoomPercent: Int {
        Int((transform.scale * 100).rounded())
    }

    var hasImage: Bool {
        model.source != nil
    }

    /// The size of the picture on show, upright.
    private var size: (width: Int, height: Int)? {
        model.source.map { ($0.displayWidth, $0.displayHeight) }
    }

    /// Width over height of the picture on show.
    var imageAspect: Double {
        size.map { Double($0.width) / Double(max($0.height, 1)) } ?? 1
    }

    /// Keeps the camera still, whatever shakes it: to work on a mask, whose handles
    /// belong to the picture.
    var holdsStill = false

    /// Where a point of the picture is in the view, in pixels of the view. The point is
    /// given as fractions of the picture's width and height.
    func viewPoint(x: Double, y: Double) -> (x: Double, y: Double)? {
        guard let photo = size else { return nil }
        return (transform.originX + x * Double(photo.width) * transform.scale, transform.originY + y * Double(photo.height) * transform.scale)
    }

    /// The point of the picture under a pixel of the view, as fractions of its size.
    func picturePoint(x: Double, y: Double) -> (x: Double, y: Double)? {
        guard let photo = size, transform.scale > 0 else { return nil }
        return ((x - transform.originX) / (Double(photo.width) * transform.scale), (y - transform.originY) / (Double(photo.height) * transform.scale))
    }

    func zoomToFit() {
        fits = true
        drawnTransform = nil
    }

    /// One pixel of the picture on one pixel of the screen, around the middle of the view.
    func zoomToActualSize() {
        guard let target else { return }
        zoom(to: 1, aroundX: Double(target.width) / 2, y: Double(target.height) / 2)
    }

    func zoom(by factor: Double) {
        guard let target else { return }
        zoom(to: transform.scale * factor, aroundX: Double(target.width) / 2, y: Double(target.height) / 2)
    }

    /// Changes the size of the picture, keeping the point under (x, y) where it is.
    func zoom(to wanted: Double, aroundX x: Double, y: Double) {
        guard let photo = size, let target else { return }
        let fitted = ViewTransform.fit(imageWidth: photo.width, imageHeight: photo.height, targetWidth: Double(target.width),
                                       targetHeight: Double(target.height), padding: padding).scale
        let scale = min(max(wanted, min(fitted, 0.05)), 16)
        let ratio = scale / transform.scale
        transform = ViewTransform(scale: scale, originX: x - (x - transform.originX) * ratio, originY: y - (y - transform.originY) * ratio)
        fits = false
        keepInView()
    }

    func pan(byX dx: Double, y dy: Double) {
        guard hasImage, !fits else { return }
        transform.originX += dx
        transform.originY += dy
        keepInView()
    }

    /// The middle of the view always lies on the picture, so it cannot be lost.
    private func keepInView() {
        guard let photo = size, let target else { return }
        let w = Double(photo.width) * transform.scale, h = Double(photo.height) * transform.scale
        let cx = Double(target.width) / 2, cy = Double(target.height) / 2
        transform.originX = min(max(transform.originX, cx - w), cx)
        transform.originY = min(max(transform.originY, cy - h), cy)
    }

    /// The picture for an area of the window that many pixels large, drawn anew if
    /// anything about it has changed. Nil when there is nothing to show.
    func texture(pixelWidth: Int, pixelHeight: Int, overlayMask: UUID? = nil) -> GPUTexture? {
        guard pixelWidth > 0, pixelHeight > 0, let source = model.source, let photo = size else { return nil }
        var resized = false
        if target == nil || target?.width != pixelWidth || target?.height != pixelHeight {
            target = model.device.makeTexture(width: pixelWidth, height: pixelHeight, format: .bgra8, renderTarget: true)
            resized = true
        }
        guard let target else { return nil }
        if drawnPhoto != model.photoVersion {
            drawnPhoto = model.photoVersion
            fits = true
        }
        if fits {
            transform = ViewTransform.fit(imageWidth: photo.width, imageHeight: photo.height, targetWidth: Double(pixelWidth),
                                          targetHeight: Double(pixelHeight), padding: padding)
        } else if resized {
            keepInView()
        }
        guard resized || drawnPicture != model.pictureVersion || drawnTransform != transform || drawnOriginal != model.showOriginal
            || drawnOverlay != overlayMask || drawnStill != holdsStill else {
            return target
        }
        let settings = model.shownGrade
        var options = FrameOptions(settings: settings)
        if model.showOriginal, let original = settings.original {
            // A developed raw file is light, not a picture: its original is what the
            // camera would have made of it.
            options.settings = original
        } else {
            options.bypass = model.showOriginal
        }
        options.overlayMask = model.showOriginal ? nil : overlayMask
        options.holdStill = holdsStill
        if let player = model.player {
            // The frame's own time, so that it looks here as it will in the export.
            options.time = model.frameTime ?? 0
            if let played = model.playedFrame {
                options.played = played / max(player.info.frameRate, 1)
            }
        }
        options.ditherAmplitude = 1.0 / 255.0
        options.background = Viewer.surround
        options.wantsHistogram = true
        let start = Date()
        do {
            try model.renderer.encode(source: source, options: options, view: transform, target: target)
        } catch {
            model.problem = ("The picture could not be drawn", error.localizedDescription)
            return nil
        }
        lastRenderTime = Date().timeIntervalSince(start)
        drawnPicture = model.pictureVersion
        drawnTransform = transform
        drawnOriginal = model.showOriginal
        drawnOverlay = overlayMask
        drawnStill = holdsStill
        return target
    }
}
