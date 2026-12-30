import Foundation

/// How the speed changes over a stretch of the clip.
public enum SpeedShape: String, Codable, CaseIterable, Identifiable {
    /// Eases to the new speed by the middle of the stretch and back again by its end.
    case sine
    /// Builds up steadily over the whole stretch, then snaps back.
    case saw
    /// Gets there, holds, and comes back, each for as long as you say.
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sine: return "Sine"
        case .saw: return "Saw"
        case .custom: return "Custom"
        }
    }
}

/// Slow motion or fast motion over a stretch of a clip, between two markers.
///
/// Like the input settings this belongs to the file: the markers are moments of this clip
/// and mean nothing on another, so pasting a grade or applying a preset leaves it alone.
public struct SpeedSettings: Codable, Equatable {
    public static let stopsRange = -3.0...3.0

    public var enabled = false
    /// The markers, in seconds of the clip as it was shot.
    public var start: Double = 0
    public var end: Double = 0
    /// The speed the stretch reaches, in stops: −1 is half speed, 1 double, 0 unchanged.
    public var stops: Double = -1
    public var shape = SpeedShape.sine
    /// For the custom shape: the parts of the stretch spent getting to the speed and
    /// coming back from it, 0…100. What is left in between is held at the speed.
    public var rampIn: Double = 25
    public var rampOut: Double = 25
    /// For the custom shape, 0…100: 0 changes speed at a steady rate, 100 eases in and out.
    public var easing: Double = 100

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpeedSettings()
        enabled = c.value(.enabled, d.enabled)
        start = c.value(.start, d.start)
        end = c.value(.end, d.end)
        stops = c.value(.stops, d.stops)
        shape = c.value(.shape, d.shape)
        rampIn = c.value(.rampIn, d.rampIn)
        rampOut = c.value(.rampOut, d.rampOut)
        easing = c.value(.easing, d.easing)
    }

    /// The speed the stretch reaches, as a factor: 0.5 is half speed.
    public var factor: Double {
        pow(2, min(max(stops, SpeedSettings.stopsRange.lowerBound), SpeedSettings.stopsRange.upperBound))
    }

    /// True when the clip plays differently for it.
    public var isOn: Bool { enabled && stops != 0 && end > start }

    /// The same stretch, switched on or off as it is, with everything else as it starts out.
    public var cleared: SpeedSettings {
        var s = SpeedSettings()
        s.enabled = enabled
        s.start = start
        s.end = end
        return s
    }

    /// How far along towards the new speed the clip is, 0…1, at `x` of the way through the
    /// stretch (0…1).
    public func weight(_ x: Double) -> Double {
        guard x >= 0, x <= 1 else { return 0 }
        switch shape {
        case .sine:
            return 0.5 - 0.5 * cos(2 * .pi * x)
        case .saw:
            return x
        case .custom:
            var up = min(max(rampIn / 100, 0), 1), down = min(max(rampOut / 100, 0), 1)
            // Two ramps that do not fit share the stretch in proportion.
            if up + down > 1 {
                (up, down) = (up / (up + down), down / (up + down))
            }
            let soft = min(max(easing / 100, 0), 1)
            func eased(_ t: Double) -> Double {
                t + (t * t * (3 - 2 * t) - t) * soft
            }
            if x < up { return eased(x / up) }
            if x > 1 - down { return eased((1 - x) / down) }
            return 1
        }
    }
}

/// A clip's speed settings worked out for its length: how fast it plays at each moment,
/// and which moment of the clip is showing at each moment of the result.
///
/// "Clip time" is the time in the file. "Played time" is the time on the clock while the
/// result plays.
public struct SpeedRamp: Equatable {
    public let settings: SpeedSettings
    /// The stretch, in clip time, kept inside the clip.
    public let start: Double
    public let end: Double
    public let duration: Double
    /// Played time used up at evenly spaced places through the stretch, as a part of the
    /// stretch's length in clip time. The first is 0.
    private let used: [Double]

    private static let steps = 1024

    /// Nil when the settings leave the clip playing as it is.
    public init?(_ settings: SpeedSettings, duration: Double) {
        guard settings.isOn, duration > 0 else { return nil }
        let start = min(max(settings.start, 0), duration), end = min(max(settings.end, 0), duration)
        // A stretch of no length has no time in which to do anything.
        guard end - start > 1e-3 else { return nil }
        self.settings = settings
        self.start = start
        self.end = end
        self.duration = duration
        let stops = log2(settings.factor)
        // Time passes at 1 / speed. Added up with the midpoint of each step, which a
        // shape that jumps at an end of the stretch does not upset.
        var used = [0.0], sum = 0.0
        used.reserveCapacity(SpeedRamp.steps + 1)
        for i in 0..<SpeedRamp.steps {
            let x = (Double(i) + 0.5) / Double(SpeedRamp.steps)
            sum += pow(2, -stops * settings.weight(x)) / Double(SpeedRamp.steps)
            used.append(sum)
        }
        self.used = used
    }

    /// How fast the clip plays at a moment of the clip: 1 outside the stretch.
    public func speed(at clipTime: Double) -> Double {
        guard clipTime >= start, clipTime < end else { return 1 }
        return pow(settings.factor, settings.weight((clipTime - start) / (end - start)))
    }

    /// How long the stretch takes to play.
    public var playedStretch: Double { (end - start) * used[SpeedRamp.steps] }

    /// How long the whole clip takes to play.
    public var playedDuration: Double { duration - (end - start) + playedStretch }

    /// When a moment of the clip comes by.
    public func playedTime(forClip clipTime: Double) -> Double {
        if clipTime <= start { return clipTime }
        if clipTime >= end { return start + playedStretch + (clipTime - end) }
        let p = (clipTime - start) / (end - start) * Double(SpeedRamp.steps)
        let i = min(Int(p), SpeedRamp.steps - 1)
        return start + (end - start) * (used[i] + (used[i + 1] - used[i]) * (p - Double(i)))
    }

    /// Which moment of the clip is showing.
    public func clipTime(forPlayed playedTime: Double) -> Double {
        if playedTime <= start { return playedTime }
        if playedTime >= start + playedStretch { return end + (playedTime - start - playedStretch) }
        let target = (playedTime - start) / (end - start)
        // The last place in the table at or before the target.
        var low = 0, high = SpeedRamp.steps
        while high - low > 1 {
            let mid = (low + high) / 2
            if used[mid] <= target {
                low = mid
            } else {
                high = mid
            }
        }
        let span = used[low + 1] - used[low]
        let part = span > 0 ? (target - used[low]) / span : 0
        return start + (end - start) * (Double(low) + part) / Double(SpeedRamp.steps)
    }
}

/// Changes the speed of sound along with the picture, the way a tape does: slower is
/// lower, faster is higher.
///
/// Samples go in and come out in pieces of any size, channels interleaved. Outside the
/// stretch they pass through untouched.
public struct SpeedResampler {
    private let channels: Int
    /// The stretch in whole samples of the source, and how many it becomes.
    private let first: Int
    private let last: Int
    private let made: Int
    private let ramp: SpeedRamp

    /// Source frames not finished with, the oldest being number `base` of the source.
    private var held: [Float] = []
    private var base = 0
    /// How many frames of the result have been made.
    private var written = 0
    private var ended = false

    public init(ramp: SpeedRamp, sampleRate: Double, channels: Int) {
        self.ramp = ramp
        self.channels = max(channels, 1)
        first = Int((ramp.start * sampleRate).rounded())
        last = max(Int((ramp.end * sampleRate).rounded()), first)
        made = Int((ramp.playedStretch * sampleRate).rounded())
    }

    /// How many frames the result has, for a source of `frames` that goes on past the stretch.
    public func length(forSource frames: Int) -> Int {
        first + made + max(frames - last, 0)
    }

    public mutating func process(_ input: [Float]) -> [Float] {
        held.append(contentsOf: input)
        return drain()
    }

    /// What is left once the source has ended.
    public mutating func finish() -> [Float] {
        ended = true
        return drain()
    }

    private var heldFrames: Int { held.count / channels }

    /// Sample `i` of the source, which must be held. Past either end the nearest repeats.
    private func sample(_ i: Int, _ channel: Int) -> Float {
        let k = min(max(i - base, 0), heldFrames - 1)
        return held[k * channels + channel]
    }

    /// The source at a place between two samples, through a smooth curve.
    private func curve(_ p: Double, _ channel: Int) -> Float {
        let i = Int(p.rounded(.down))
        let t = Float(p - Double(i))
        let a = sample(i - 1, channel), b = sample(i, channel), c = sample(i + 1, channel), d = sample(i + 2, channel)
        return b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)))
    }

    /// The average of the source between two places, which is what keeps fast playback
    /// from turning the highest sounds into noise.
    private func average(_ from: Double, _ to: Double, _ channel: Int) -> Float {
        let i0 = Int(from.rounded(.down)), i1 = Int(to.rounded(.down))
        func line(_ i: Int, _ t0: Double, _ t1: Double) -> Double {
            // The area under the straight line from sample i to i + 1, between t0 and t1.
            let a = Double(sample(i, channel)), b = Double(sample(i + 1, channel))
            return (t1 - t0) * (a + (b - a) * (t0 + t1) / 2)
        }
        var sum = 0.0
        if i0 == i1 {
            sum = line(i0, from - Double(i0), to - Double(i0))
        } else {
            sum = line(i0, from - Double(i0), 1)
            var i = i0 + 1
            while i < i1 {
                sum += line(i, 0, 1)
                i += 1
            }
            sum += line(i1, 0, to - Double(i1))
        }
        return Float(sum / (to - from))
    }

    /// Where frame `n` of the stretch's result lies in the source, in samples.
    private func place(_ n: Int) -> Double {
        guard made > 0 else { return Double(last) }
        let played = ramp.start + ramp.playedStretch * Double(n) / Double(made)
        let clip = ramp.clipTime(forPlayed: played)
        return Double(first) + (clip - ramp.start) / (ramp.end - ramp.start) * Double(last - first)
    }

    private mutating func drain() -> [Float] {
        var out: [Float] = []
        while true {
            let available = base + heldFrames
            if written < first {
                // Before the stretch: as it is.
                let count = min(first, available) - written
                guard count > 0 else { break }
                let from = (written - base) * channels
                out.append(contentsOf: held[from..<(from + count * channels)])
                written += count
            } else if written < first + made {
                let n = written - first
                let at = place(n), next = place(n + 1)
                let wide = next - at
                // Fast playback takes the average of what goes by, and that stays inside
                // the stretch.
                let from = max(at - wide / 2, Double(first)), to = min(at + wide / 2, Double(last))
                // The curve looks two samples ahead, the average one.
                let needed = Int((wide > 1 ? to : at).rounded(.down)) + 3
                guard available >= needed || ended else { break }
                if heldFrames == 0 || Double(available) <= at {
                    // The source ended before the stretch did.
                    written = first + made
                    continue
                }
                for channel in 0..<channels {
                    out.append(wide > 1 ? average(from, to, channel) : curve(at, channel))
                }
                written += 1
            } else {
                // After it: as it is, from the end marker on.
                let source = last + (written - first - made)
                let count = available - source
                guard count > 0 else { break }
                let from = (source - base) * channels
                out.append(contentsOf: held[from..<(from + count * channels)])
                written += count
            }
            forget()
        }
        return out
    }

    /// Lets go of the source that will not be looked at again.
    private mutating func forget() {
        let keepFrom: Int
        if written < first {
            keepFrom = written
        } else if written < first + made {
            let at = place(written - first), wide = place(written - first + 1) - at
            keepFrom = Int((at - max(wide, 1)).rounded(.down)) - 2
        } else {
            keepFrom = last + (written - first - made)
        }
        let drop = min(max(keepFrom - base, 0), heldFrames)
        // Not after every sample: moving what is held costs as much as it holds.
        if drop >= 4096 || (drop > 0 && drop == heldFrames) {
            held.removeFirst(drop * channels)
            base += drop
        }
    }
}
