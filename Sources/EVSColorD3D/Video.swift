import EVSColorCore
import Foundation

/// Small copies of recent frames, for the echo.
///
/// The copies are of the file's own frames, before the lens and the grade, so changing a
/// setting never makes them out of date. They are found by their time in the clip.
final class FrameHistory {
    struct Entry {
        var time: Double
        var texture: GPUTexture
    }

    /// Room for the copies, in bytes. At four bytes a pixel a second's worth of 60 frames
    /// is kept at about 1500 × 850, and a third of a second at full HD.
    static let budget = 320 << 20
    static let longestSide = 1920
    /// Ten bits a channel, like the video the frames come from.
    static let pixelFormat = GPUFormat.rgb10a2

    /// Oldest first.
    private(set) var entries: [Entry] = []
    private var spare: [GPUTexture] = []
    private var size = (width: 0, height: 0)

    /// Times closer together than this are the same frame.
    static let sameFrame = 0.001
    /// Above 80 frames a second some are passed over: an echo shows no difference.
    static let closest = 1.0 / 80

    /// True when there is already a copy from just before `time`.
    func hasNeighbour(before time: Double) -> Bool {
        entries.contains { $0.time < time && time - $0.time < FrameHistory.closest }
    }

    func contains(_ time: Double) -> Bool {
        entries.contains { abs($0.time - time) < FrameHistory.sameFrame }
    }

    func removeAll() {
        entries = []
        spare = []
        size = (0, 0)
    }

    /// The size to keep copies at, when `count` of them have to fit.
    static func copySize(width: Int, height: Int, count: Int) -> (width: Int, height: Int) {
        let longest = Double(max(width, height, 1))
        let pixels = Double(budget) / 4 / Double(max(count, 1))
        let scale = min(1, Double(longestSide) / longest, (pixels / Double(max(width * height, 1))).squareRoot())
        return (max(Int(Double(width) * scale), 1), max(Int(Double(height) * scale), 1))
    }

    /// A texture for the copy of the frame at `time`, which the caller then draws into.
    /// Copies the echo at `current` cannot reach any more, and ones from elsewhere in the
    /// clip, are reused for it.
    func makeRoom(for time: Double, current: Double, reach: Double, width: Int, height: Int, device: GPUDevice) -> GPUTexture? {
        // Settings that call for clearly larger or smaller copies start over.
        let grown = Double(width) / Double(max(size.width, 1))
        if size.width == 0 || grown > 1.2 || grown < 0.8 || (width > height) != (size.width > size.height) {
            removeAll()
            size = (width, height)
        }
        // A little slack on both sides, for stepping back and forth.
        let kept = (current - reach - 0.1)...(current + 0.1)
        for entry in entries where !kept.contains(entry.time) {
            spare.append(entry.texture)
        }
        entries.removeAll { !kept.contains($0.time) }
        // A clip with a very high frame rate must not use more memory than planned.
        if (entries.count + 1) * size.width * size.height * 4 > FrameHistory.budget, !entries.isEmpty {
            spare.append(entries.removeFirst().texture)
        }
        let texture: GPUTexture
        if let reused = spare.popLast() {
            texture = reused
        } else {
            guard let made = device.makeTexture(width: size.width, height: size.height, format: FrameHistory.pixelFormat, renderTarget: true) else {
                return nil
            }
            texture = made
        }
        // More than a couple of spares are not coming back into use.
        if spare.count > 2 {
            spare.removeLast(spare.count - 2)
        }
        let index = entries.firstIndex { $0.time > time } ?? entries.count
        entries.insert(Entry(time: time, texture: texture), at: index)
        return texture
    }

    /// The frame shown at `time`: the last one that began by then. Nil when that frame
    /// was not kept, which shows as a gap longer than `step`.
    func frame(at time: Double, step: Double) -> GPUTexture? {
        guard let entry = entries.last(where: { $0.time <= time + FrameHistory.sameFrame }) else { return nil }
        return time - entry.time <= step ? entry.texture : nil
    }
}

/// The two textures a frame of video lies in on the graphics card: luma, and Cb and Cr
/// side by side at half the size, as 16-bit samples with the value in the top bits.
public final class VideoTextures {
    public let device: GPUDevice
    public private(set) var luma: GPUTexture?
    public private(set) var chroma: GPUTexture?

    public init(device: GPUDevice) {
        self.device = device
    }

    /// Puts a frame onto the graphics card. Rows of `lumaRowBytes` and `chromaRowBytes`.
    /// False when there is no room for it.
    @discardableResult
    public func write(luma: UnsafeRawBufferPointer, lumaRowBytes: Int, width: Int, height: Int,
                      chroma: UnsafeRawBufferPointer, chromaRowBytes: Int, chromaWidth: Int, chromaHeight: Int) -> Bool {
        if self.luma?.width != width || self.luma?.height != height {
            self.luma = device.makeTexture(width: width, height: height, format: .r16)
        }
        if self.chroma?.width != chromaWidth || self.chroma?.height != chromaHeight {
            self.chroma = device.makeTexture(width: chromaWidth, height: chromaHeight, format: .rg16)
        }
        guard let lumaTexture = self.luma, let chromaTexture = self.chroma else { return false }
        lumaTexture.write(luma, rowBytes: lumaRowBytes)
        chromaTexture.write(chroma, rowBytes: chromaRowBytes)
        return true
    }

    /// The frame last written, as the renderer takes it.
    public func source(rows: [Vec4], chromaOffset: SIMD2<Float>, quarterTurns: Int, primaries: Primaries) -> FrameSource? {
        guard let luma, let chroma else { return nil }
        return FrameSource(pixels: .yuv(luma: luma, chroma: chroma, rows: rows, chromaOffset: chromaOffset), storedWidth: luma.width,
                           storedHeight: luma.height, quarterTurns: quarterTurns, primaries: primaries)
    }
}

/// The two textures a finished frame is drawn into for a movie, and read back from.
public final class VideoOutput {
    public let width: Int
    public let height: Int
    public let rgb: GPUTexture
    public let luma: GPUTexture
    public let chroma: GPUTexture

    public init(renderer: Renderer, width: Int, height: Int) throws {
        self.width = width
        self.height = height
        rgb = try renderer.makeOutputTexture(width: width, height: height)
        guard let luma = renderer.device.makeTexture(width: width, height: height, format: .r16, renderTarget: true),
              let chroma = renderer.device.makeTexture(width: width / 2, height: height / 2, format: .rg16, renderTarget: true) else {
            throw RendererError.resource("the movie's frame")
        }
        self.luma = luma
        self.chroma = chroma
    }

    /// Draws a frame, graded, and gives it back as two planes of 16-bit samples: luma,
    /// and Cb and Cr side by side at half the size. `rows` say how R′G′B′ becomes them.
    public func render(_ renderer: Renderer, source: FrameSource, options: FrameOptions, rows: [Vec4]) throws -> (luma: [UInt8], chroma: [UInt8]) {
        // Fill the output exactly, even if rounding to even sizes trimmed a pixel.
        let view = ViewTransform(scale: Double(width) / Double(max(source.displayWidth, 1)), originX: 0, originY: 0)
        try renderer.encode(source: source, options: options, view: view, target: rgb)
        try renderer.encodeYCbCr(rgb: rgb, luma: luma, chroma: chroma, rows: rows)
        guard let lumaBytes = luma.bytes(), let chromaBytes = chroma.bytes() else {
            throw RendererError.resource("reading the frame back")
        }
        return (lumaBytes, chromaBytes)
    }
}
