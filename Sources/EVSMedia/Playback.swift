import EVSColorCore
import Foundation

/// The sound of a movie as it plays, from any moment of the clip on. Where the clip
/// changes speed the sound changes with it, the way a tape does: slower is lower.
///
/// After the movie's sound has ended there is silence, for as long as it is asked for,
/// so that a clock that runs on the sound keeps running.
public final class PlayedAudio {
    private let movie: Movie
    private let ramp: SpeedRamp?
    public let rate: Int
    public let channels: Int

    /// Frames of the source that are held; the first is number `base` of the source,
    /// counted from the start of the clip.
    private var held: [Float] = []
    private var base = 0
    private var hasBase = false
    private var sourceEnded = false
    /// When the next frame of the result plays, on the clock.
    private var played: Double

    public init(movie: Movie, from clipTime: Double, ramp: SpeedRamp?, rate: Int, channels: Int) {
        self.movie = movie
        self.ramp = ramp
        self.rate = rate
        self.channels = max(channels, 1)
        played = ramp?.playedTime(forClip: clipTime) ?? clipTime
        movie.seekAudio(to: max(clipTime, 0))
    }

    /// Where in the source, in frames, the moment `played` on the clock lies.
    private func place(_ played: Double) -> Double {
        (ramp?.clipTime(forPlayed: played) ?? played) * Double(rate)
    }

    private var heldFrames: Int { held.count / channels }

    /// Reads on until frame `last` of the source is held, or the source has ended.
    private func hold(upTo last: Int) {
        while !sourceEnded, !hasBase || base + heldFrames <= last {
            guard let more = movie.readAudio(frames: 4096, rate: rate, channels: channels) else {
                sourceEnded = true
                break
            }
            if !hasBase {
                base = Int((more.time * Double(rate)).rounded())
                hasBase = true
            }
            held.append(contentsOf: more.samples)
        }
    }

    /// Frame `i` of the source; silence where there is none.
    private func sample(_ i: Int, _ channel: Int) -> Float {
        let k = i - base
        return k >= 0 && k < heldFrames ? held[k * channels + channel] : 0
    }

    /// The next `frames` frames, the channels side by side.
    public func read(frames: Int) -> [Float] {
        var out = [Float](repeating: 0, count: frames * channels)
        guard frames > 0 else { return out }
        // The places are worked out for a few frames at a time and are evenly spaced in
        // between: the speed changes far more slowly than that.
        let block = 64
        var done = 0
        while done < frames {
            let count = min(block, frames - done)
            let from = place(played), to = place(played + Double(count) / Double(rate))
            let step = (to - from) / Double(count)
            hold(upTo: Int(to.rounded(.up)) + 1)
            if abs(step - 1) < 1e-9, abs(from - from.rounded()) < 1e-6 {
                // At its own speed: the frames as they are.
                let first = Int(from.rounded())
                for n in 0..<count {
                    for channel in 0..<channels {
                        out[(done + n) * channels + channel] = sample(first + n, channel)
                    }
                }
            } else {
                for n in 0..<count {
                    let at = from + step * Double(n)
                    for channel in 0..<channels {
                        out[(done + n) * channels + channel] = step > 1 ? average(at, at + step, channel) : between(at, channel)
                    }
                }
            }
            played += Double(count) / Double(rate)
            done += count
            forget(before: Int(to.rounded(.down)) - 2)
        }
        return out
    }

    /// The source at a place between two frames.
    private func between(_ place: Double, _ channel: Int) -> Float {
        let i = Int(place.rounded(.down))
        let t = Float(place - Double(i))
        let a = sample(i, channel), b = sample(i + 1, channel)
        return a + (b - a) * t
    }

    /// The average of the frames that go by between two places, which keeps fast
    /// playback from turning the highest sounds into noise.
    private func average(_ from: Double, _ to: Double, _ channel: Int) -> Float {
        let first = Int(from.rounded(.down)), last = max(Int(to.rounded(.up)) - 1, first)
        var sum: Float = 0
        for i in first...last {
            sum += sample(i, channel)
        }
        return sum / Float(last - first + 1)
    }

    private func forget(before frame: Int) {
        let drop = min(max(frame - base, 0), heldFrames)
        // Not after every block: moving what is held costs as much as it holds.
        if drop >= 8192 {
            held.removeFirst(drop * channels)
            base += drop
        }
    }
}

extension MovieFrame {
    /// A small picture of the frame as it was recorded, upright, for a list of files:
    /// red, green, blue and alpha (255), a byte each, row by row from the top.
    public func small(maxSide: Int, info: MovieInfo) -> RawThumbnail {
        let turns = ((info.quarterTurns % 4) + 4) % 4
        let shownWidth = turns % 2 == 0 ? width : height, shownHeight = turns % 2 == 0 ? height : width
        let scale = min(1, Double(maxSide) / Double(max(shownWidth, shownHeight, 1)))
        let outWidth = max(Int((Double(shownWidth) * scale).rounded()), 1), outHeight = max(Int((Double(shownHeight) * scale).rounded()), 1)
        let rows = info.rows(bitDepth: bitDepth)
        var pixels = [UInt8](repeating: 255, count: outWidth * outHeight * 4)
        // A few samples for every pixel, spread over the part of the frame it stands for.
        let taps = scale < 0.5 ? 3 : 1
        for y in 0..<outHeight {
            for x in 0..<outWidth {
                var sum = SIMD3<Float>(0, 0, 0)
                for ty in 0..<taps {
                    for tx in 0..<taps {
                        // A place in the upright picture, 0…1, and the same place as stored.
                        let u = (Double(x) + (Double(tx) + 0.5) / Double(taps)) / Double(outWidth)
                        let v = (Double(y) + (Double(ty) + 0.5) / Double(taps)) / Double(outHeight)
                        let stored: (Double, Double)
                        switch turns {
                        case 1: stored = (v, 1 - u)
                        case 2: stored = (1 - u, 1 - v)
                        case 3: stored = (1 - v, u)
                        default: stored = (u, v)
                        }
                        let px = min(Int(stored.0 * Double(width)), width - 1), py = min(Int(stored.1 * Double(height)), height - 1)
                        let cx = min(px * chromaWidth / max(width, 1), chromaWidth - 1), cy = min(py * chromaHeight / max(height, 1), chromaHeight - 1)
                        let l = Float(luma[py * width + px]) / 65535
                        let cb = Float(chroma[(cy * chromaWidth + cx) * 2]) / 65535
                        let cr = Float(chroma[(cy * chromaWidth + cx) * 2 + 1]) / 65535
                        sum += SIMD3<Float>(
                            rows[0].x * l + rows[0].y * cb + rows[0].z * cr + rows[0].w,
                            rows[1].x * l + rows[1].y * cb + rows[1].z * cr + rows[1].w,
                            rows[2].x * l + rows[2].y * cb + rows[2].z * cr + rows[2].w)
                    }
                }
                let colour = sum / Float(taps * taps)
                let at = (y * outWidth + x) * 4
                pixels[at] = UInt8((min(max(colour.x, 0), 1) * 255).rounded())
                pixels[at + 1] = UInt8((min(max(colour.y, 0), 1) * 255).rounded())
                pixels[at + 2] = UInt8((min(max(colour.z, 0), 1) * 255).rounded())
            }
        }
        return RawThumbnail(width: outWidth, height: outHeight, pixels: pixels)
    }
}
