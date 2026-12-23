import EVSColorCore
import Foundation
import Metal

/// Small copies of recent frames, for the echo.
///
/// The copies are of the file's own frames, before the lens and the grade, so changing a
/// setting never makes them out of date. They are found by their time in the clip.
final class FrameHistory {
    struct Entry {
        var time: Double
        var texture: MTLTexture
    }

    /// Room for the copies, in bytes. At four bytes a pixel a second's worth of 60 frames
    /// is kept at about 1500 × 850, and a third of a second at full HD.
    static let budget = 320 << 20
    static let longestSide = 1920
    /// Ten bits a channel, like the video the frames come from.
    static let pixelFormat = MTLPixelFormat.bgr10a2Unorm

    /// Oldest first.
    private(set) var entries: [Entry] = []
    private var spare: [MTLTexture] = []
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
    func makeRoom(for time: Double, current: Double, reach: Double, width: Int, height: Int, device: MTLDevice) -> MTLTexture? {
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
        let texture: MTLTexture
        if let reused = spare.popLast() {
            texture = reused
        } else {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: FrameHistory.pixelFormat, width: size.width, height: size.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let made = device.makeTexture(descriptor: d) else { return nil }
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
    func frame(at time: Double, step: Double) -> MTLTexture? {
        guard let entry = entries.last(where: { $0.time <= time + FrameHistory.sameFrame }) else { return nil }
        return time - entry.time <= step ? entry.texture : nil
    }
}
