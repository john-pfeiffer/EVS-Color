import Foundation

/// How the effects that move by themselves move: camera shake, the wobble, flicker and
/// dirt of old film, the bursts of a glitch and the drift of light leaks.
///
/// Everything here depends only on the time in the clip and the effect's settings, so a
/// frame always looks the same: in the viewer, after a jump, and in the exported file.
public enum EffectMotion {
    // MARK: - Chance

    /// A random number (0..<1) that is always the same for the same place in a series.
    static func random(_ index: Int, _ series: Int) -> Double {
        var x = UInt64(bitPattern: Int64(index)) &* 0x9E37_79B9_7F4A_7C15
        x ^= UInt64(bitPattern: Int64(series)) &* 0xD1B5_4A32_D192_ED03
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / 9_007_199_254_740_992
    }

    /// Smooth wandering between -1 and 1, turning about once per unit of `t`.
    static func wander(_ t: Double, _ series: Int) -> Double {
        let cell = t.rounded(.down)
        let f = t - cell
        let i = Int(cell)
        let a = random(i, series) * 2 - 1, b = random(i + 1, series) * 2 - 1
        let fade = f * f * f * (f * (f * 6 - 15) + 10)
        let value = a * f * (1 - fade) + b * (f - 1) * fade
        return min(max(value * 2, -1), 1)
    }

    // MARK: - Camera

    /// Where the camera points: moved by a part of the picture's height, turned by radians.
    public struct Pose: Equatable {
        public var x = 0.0
        public var y = 0.0
        public var angle = 0.0

        public init(x: Double = 0, y: Double = 0, angle: Double = 0) {
            self.x = x
            self.y = y
            self.angle = angle
        }

        static func + (a: Pose, b: Pose) -> Pose {
            Pose(x: a.x + b.x, y: a.y + b.y, angle: a.angle + b.angle)
        }
    }

    /// The furthest a shaken or wobbling camera ever gets from rest.
    public static func furthest(_ s: GradeSettings) -> Pose {
        var pose = Pose()
        if s.shake.isOn {
            pose = pose + shakeRange(s.shake)
        }
        if s.film.isOn {
            pose = pose + wobbleRange(s.film)
        }
        return pose
    }

    /// Shake and wobble together.
    public static func pose(_ s: GradeSettings, at time: Double) -> Pose {
        var pose = Pose()
        if s.shake.isOn {
            pose = pose + shake(s.shake, at: time)
        }
        if s.film.isOn {
            pose = pose + wobble(s.film, at: time)
        }
        return pose
    }

    /// How much of the picture's width and height can be shown without its edges ever
    /// coming into view. The same for the whole clip, so the picture does not breathe.
    public static func crop(for furthest: Pose, aspect: Double) -> Double {
        let hx = aspect / 2, hy = 0.5
        let c = cos(furthest.angle), s = sin(furthest.angle)
        return max(min((hx - furthest.x) / (hx * c + hy * s), (hy - furthest.y) / (hx * s + hy * c)), 0.1)
    }

    private static func shakeRange(_ s: ShakeSettings) -> Pose {
        let a = pow(min(max(s.amount / 100, 0), 1), 1.4)
        switch s.style {
        case .handheld: return Pose(x: 0.055 * a, y: 0.05 * a, angle: 0.03 * a)
        case .hits: return Pose(x: 0.06 * a, y: 0.07 * a, angle: 0.03 * a)
        }
    }

    /// Never past the range, and hardly ever near it: the ends are approached softly.
    private static func soft(_ v: Double) -> Double {
        tanh(v)
    }

    public static func shake(_ s: ShakeSettings, at time: Double) -> Pose {
        let range = shakeRange(s)
        // 50 is natural speed; each end is about two and a half times slower or faster.
        let rate = pow(2.5, (s.speed - 50) / 50)
        let t = time * rate
        // A hand: slow drifting with corrections on top and a little tremor. The octaves
        // are not multiples of each other, so nothing repeats.
        func hand(_ t: Double, _ series: Int) -> Double {
            0.95 * wander(t * 0.62, series) + 0.42 * wander(t * 1.73, series + 1)
                + 0.17 * wander(t * 4.1, series + 2) + 0.06 * wander(t * 8.7, series + 3)
        }
        switch s.style {
        case .handheld:
            return Pose(
                x: range.x * soft(hand(t, 11) * 1.15),
                y: range.y * soft(hand(t, 21) * 1.15),
                angle: range.angle * soft(hand(t * 0.8, 31)))
        case .hits:
            var x = 0.12 * hand(t, 41), y = 0.12 * hand(t, 51), turn = 0.12 * hand(t, 61)
            // Knocks at irregular moments. Each throws the camera one way and it swings
            // back, a few times, losing force.
            let spacing = 0.9
            let cell = Int((t / spacing).rounded(.down))
            for i in (cell - 2)...cell {
                let force = random(i, 71)
                // A fifth of them does not come, which leaves some longer calms.
                guard force > 0.2 else { continue }
                let since = t - (Double(i) + 0.75 * random(i, 72)) * spacing
                guard since > 0 else { continue }
                let strength = 0.35 + 1.0 * (force - 0.2) / 0.8
                let direction = random(i, 73) * 2 * .pi
                let fade = strength * exp(-since / 0.17)
                let pitch = 6.5 + 2.5 * random(i, 74)
                let swing = fade * sin(2 * .pi * pitch * since)
                let rattle = fade * exp(-since / 0.08) * sin(2 * .pi * pitch * 2.7 * since)
                x += swing * cos(direction) * 0.8 + rattle * 0.25 * sin(direction)
                y += swing * sin(direction) * 1.1 + rattle * 0.25 * cos(direction)
                turn += fade * sin(2 * .pi * pitch * 0.8 * since) * (random(i, 75) * 2 - 1)
            }
            return Pose(x: range.x * soft(x), y: range.y * soft(y), angle: range.angle * soft(turn))
        }
    }

    // MARK: - Old film

    /// Old film runs at its own speed, whatever the clip's.
    static let filmRate = 24.0

    static func filmFrame(_ time: Double) -> Int {
        Int((time * filmRate + 0.05).rounded(.down))
    }

    private static func wobbleRange(_ s: FilmSettings) -> Pose {
        let a = min(max(s.wobble / 100, 0), 1)
        return Pose(x: 0.004 * a, y: 0.009 * a, angle: 0.0012 * a)
    }

    /// The frame does not sit in the same place in the gate each time: it floats, and now
    /// and then the claw misses a little.
    static func wobble(_ s: FilmSettings, at time: Double) -> Pose {
        let range = wobbleRange(s)
        let frame = filmFrame(time), seed = 1000 * Int(s.variation.rounded())
        let jitter = random(frame, seed + 101) * 2 - 1
        let slip = random(frame, seed + 102) > 0.985 ? 0.9 : 0
        return Pose(
            x: range.x * soft(0.9 * wander(time * 1.1, seed + 103) + 0.25 * (random(frame, seed + 104) * 2 - 1)),
            y: range.y * soft(0.9 * wander(time * 1.9, seed + 105) + 0.3 * jitter + slip),
            angle: range.angle * soft(wander(time * 0.7, seed + 106)))
    }

    /// How much brighter or darker the lamp is at this moment, in stops.
    public static func flicker(_ s: FilmSettings, at time: Double) -> Double {
        guard s.isOn, s.flicker > 0 else { return 0 }
        let seed = 1000 * Int(s.variation.rounded())
        let quick = random(filmFrame(time), seed + 111) * 2 - 1
        let slow = wander(time * 2.3, seed + 112)
        return s.flicker / 100 * (0.2 * quick + 0.24 * slow)
    }

    /// Something on the film, or in the gate of the projector.
    public struct FilmMark: Equatable {
        public enum Kind: Int {
            /// A speck of dust: `size` is its radius.
            case speck
            /// A hair or fibre: `size` is half its length.
            case hair
            /// A scratch along the film: `size` is half its length, `angle` how far it
            /// leans (sideways for each picture height down) and `bend` how broken it is.
            case scratch
        }

        public var kind: Kind
        /// Centre, x in picture heights from the middle, y from the middle, downwards.
        public var x: Double
        public var y: Double
        /// In picture heights.
        public var size: Double
        public var angle: Double
        /// How much a hair curls, or how much a speck is stretched.
        public var bend: Double
        /// Above 0 lets light through, below 0 holds it back.
        public var strength: Double
        /// Tells the outlines of two marks apart.
        public var seed: Double
        /// Half the width of a hair or scratch, in picture heights.
        public var width = 0.0
        /// How deep a scratch goes, 0…1: a deep one has reached the film's colours, and
        /// the light that comes through it is tinted.
        public var tone = 0.0
    }

    public static let maxFilmMarks = 36

    /// How many times larger or smaller a Size setting makes things: 50 leaves them as
    /// they are, and each end is three times smaller or larger.
    public static func scale(_ size: Double) -> Double {
        pow(3, (min(max(size, 0), 100) - 50) / 50)
    }

    /// Where a scratch lies across the film at one place along it. Whatever scratches a
    /// film stays where it is while the film runs past, so the scratch is one long line
    /// down the reel and every frame shows the next piece of it.
    private static func scratchPlace(_ home: Double, along frame: Double, _ own: Int) -> Double {
        home + 0.0045 * wander(frame / 11, own + 11) + 0.0012 * wander(frame / 2.7, own + 12)
    }

    /// The dirt on one frame of film. Dust is somewhere else on every frame, and a hair
    /// caught in the gate stays for a while and trembles. A scratch keeps its place for a
    /// second or two, but no two frames show it alike: it breaks off, thins out and is
    /// missing altogether from some.
    public static func filmMarks(_ s: FilmSettings, at time: Double, aspect: Double) -> [FilmMark] {
        guard s.isOn, s.dust > 0 else { return [] }
        let dust = min(max(s.dust / 100, 0), 1)
        let frame = filmFrame(time), seed = 1000 * Int(s.variation.rounded())
        let larger = scale(s.size), wider = larger.squareRoot()
        var marks: [FilmMark] = []

        // Scratches first, so there is always room for them.
        for lane in 0..<3 {
            let length = 26 + 19 * lane
            let t = Double(frame + 7 * lane) / Double(length)
            let turn = Int(t.rounded(.down)), part = t - t.rounded(.down)
            let own = seed + 500 + 40 * lane
            guard random(turn, own) < 0.12 + 0.5 * dust else { continue }
            // It is there for a part of its turn only.
            let begins = 0.6 * random(turn, own + 1)
            let lasts = (0.15 + 0.85 * random(turn, own + 2)) * (1 - begins)
            guard part >= begins, part < begins + lasts else { continue }
            let home = (random(turn, own + 3) - 0.5) * 0.94 * aspect
            let light = random(turn, own + 4) < 0.7
            let wide = (0.00045 + 0.0007 * pow(random(turn, own + 5), 2)) * wider
            let broken = random(turn, own + 6)
            // Often a second, fainter line runs close by.
            let strands = random(turn, own + 7) < 0.4 ? 2 : 1
            let apart = (0.002 + 0.005 * random(turn, own + 8)) * (random(turn, own + 9) < 0.5 ? 1 : -1)
            let weave = 0.0009 * (random(frame, own + 10) - 0.5)
            let tone = random(turn, own + 13)
            let top = scratchPlace(home, along: Double(frame), own)
            let bottom = scratchPlace(home, along: Double(frame + 1), own)
            for strand in 0..<strands {
                let n = own + 20 + 10 * strand
                guard random(frame, n) <= (strand == 0 ? 0.82 : 0.6) else { continue }
                // From top to bottom on about half the frames, a piece of that on the rest.
                let whole = random(frame, n + 1) < 0.55
                let half = whole ? 0.62 : 0.06 + 0.4 * pow(random(frame, n + 2), 2)
                let force = (0.3 + 0.55 * dust) * (0.35 + 0.65 * pow(random(frame, n + 4), 1.5)) * (strand == 0 ? 1 : 0.55)
                marks.append(FilmMark(
                    kind: .scratch, x: (top + bottom) / 2 + weave + apart * Double(strand),
                    y: whole ? 0 : (random(frame, n + 3) - 0.5) * (1.1 - half),
                    size: half, angle: bottom - top,
                    bend: min(max(broken + 0.3 * (random(frame, n + 5) - 0.5), 0), 1),
                    strength: (light ? 1 : -1) * force, seed: random(frame, n + 6) * 50,
                    width: wide * (0.75 + 0.5 * random(frame, n + 7)) * (strand == 0 ? 1 : 0.7), tone: tone))
            }
        }

        // Rain: short scratches that are gone with the frame.
        let drops = Int((dust * (0.4 + 3.2 * pow(random(frame, seed + 641), 2.5)) + 0.7 * random(frame, seed + 642)).rounded(.down))
        for i in 0..<min(drops, 4) {
            let n = frame * 8 + i
            marks.append(FilmMark(
                kind: .scratch, x: (random(n, seed + 651) - 0.5) * aspect, y: random(n, seed + 652) - 0.5,
                size: 0.025 + 0.22 * pow(random(n, seed + 653), 2), angle: 0.012 * (random(n, seed + 654) - 0.5),
                bend: 0.15 + 0.5 * random(n, seed + 655),
                strength: (random(n, seed + 656) < 0.75 ? 1 : -1) * (0.3 + 0.55 * random(n, seed + 657)),
                seed: random(n, seed + 658) * 50, width: (0.0004 + 0.0005 * random(n, seed + 659)) * wider,
                tone: random(n, seed + 660)))
        }

        // A hair in the gate, coming in from the top or bottom edge.
        let stay = time / 2.6
        let visit = Int(stay.rounded(.down))
        if random(visit, seed + 201) < 0.2 + 0.4 * dust {
            let bottom = random(visit, seed + 202) < 0.6
            let half = (0.04 + 0.06 * random(visit, seed + 206)) * larger
            marks.append(FilmMark(
                kind: .hair, x: (random(visit, seed + 203) - 0.5) * 0.9 * aspect + 0.0015 * (random(frame, seed + 204) - 0.5),
                y: (bottom ? 1 : -1) * (0.5 - 0.35 * half) + 0.002 * (random(frame, seed + 205) - 0.5),
                size: half,
                angle: (random(visit, seed + 207) < 0.5 ? 1 : -1) * (0.75 + 0.6 * random(visit, seed + 208))
                    + 0.03 * (random(frame, seed + 211) - 0.5),
                bend: random(visit, seed + 209) * 2 - 1, strength: -0.8, seed: random(visit, seed + 210) * 50,
                width: (0.0008 + 0.0005 * random(visit, seed + 212)) * wider))
        }

        // Dust. Some frames are nearly clean and some are dirty.
        let dirt = pow(random(frame, seed + 221), 2.2)
        let count = Int((dust * (4 + 34 * dirt * (0.35 + 0.65 * dust)) + random(frame, seed + 222)).rounded(.down))
        for i in 0..<max(min(count, maxFilmMarks - marks.count), 0) {
            let n = frame * 64 + i
            // Now and then a fibre: short, thin and fainter than a speck.
            let isHair = random(n, seed + 231) < 0.07
            // Mostly small, with a rare large flake.
            let flake = pow(random(n, seed + 232), 5)
            let light = random(n, seed + 233) < 0.45
            let force = isHair ? 0.3 + 0.45 * random(n, seed + 239) : 0.45 + 0.55 * random(n, seed + 239)
            marks.append(FilmMark(
                kind: isHair ? .hair : .speck,
                x: (random(n, seed + 234) - 0.5) * aspect, y: random(n, seed + 235) - 0.5,
                size: (isHair ? 0.008 + 0.03 * pow(random(n, seed + 236), 1.5) : 0.0013 + 0.0085 * flake) * larger,
                angle: random(n, seed + 237) * 2 * .pi, bend: random(n, seed + 238) * 2 - 1,
                strength: (light ? 1 : -1) * force, seed: random(n, seed + 240) * 50,
                width: isHair ? (0.0003 + 0.0004 * random(n, seed + 241)) * wider : 0))
        }
        return marks
    }

    // MARK: - Glitch

    /// What a glitch is doing at one moment.
    public struct Burst: Equatable {
        /// 0 is calm, 1 the worst of it.
        public var strength = 0.0
        /// The pattern holds still for a few frames at a time, then changes.
        public var pattern = 0

        public init(strength: Double = 0, pattern: Int = 0) {
            self.strength = strength
            self.pattern = pattern
        }
    }

    public static func burst(_ s: GlitchSettings, at time: Double) -> Burst {
        guard s.isOn else { return Burst() }
        let seed = 1000 * Int(s.variation.rounded())
        let often = min(max(s.frequency / 100, 0), 1)
        // The clip is cut into stretches; each may hold one burst somewhere inside it.
        let spacing = 2.6 * pow(0.22, often)
        let cell = Int((time / spacing).rounded(.down))
        var strength = 0.0
        for i in (cell - 1)...cell {
            guard random(i, seed + 301) < 0.6 + 0.35 * often else { continue }
            let length = 0.14 + 0.42 * pow(random(i, seed + 302), 2)
            let since = time - (Double(i) + random(i, seed + 303) * max(1 - length / spacing, 0)) * spacing
            guard since >= 0, since < length else { continue }
            // It breaks off at once and mends in fits and starts.
            let left = 1 - since / length
            strength = max(strength, (0.45 + 0.55 * random(i, seed + 304)) * (0.4 + 0.6 * left))
        }
        let step = Int((time * 14).rounded(.down))
        // Within a burst some moments are clean, which is what makes it stutter.
        if random(step, seed + 305) < 0.18 {
            strength *= 0.15
        }
        return Burst(strength: strength, pattern: (step &* 7 &+ seed) % 100_003)
    }

    // MARK: - Light leaks

    /// One patch of stray light.
    public struct Leak: Equatable {
        /// Centre in picture heights from the middle.
        public var x: Double
        public var y: Double
        /// Direction of its long side.
        public var angle: Double
        /// Half its length and width in picture heights.
        public var length: Double
        public var width: Double
        public var strength: Double
    }

    public static let maxLeaks = 4

    public static func leaks(_ s: LeakSettings, at time: Double, aspect: Double) -> [Leak] {
        guard s.isOn else { return [] }
        let seed = 1000 * Int(s.variation.rounded())
        let rate = 0.32 * pow(3, (s.speed - 50) / 50)
        let t = time * rate
        let amount = pow(min(max(s.amount / 100, 0), 1), 1.5)
        // Two and a half times smaller or larger at the ends, which is as far as a patch
        // goes before it is a dot or fills the picture.
        let larger = pow(2.5, (min(max(s.size, 0), 100) - 50) / 50)
        return (0..<maxLeaks).map { i in
            let own = seed + 401 + i * 20
            // Light gets in at the edges: mostly the sides, now and then the top or bottom.
            // It moves along the edge and in and out of the picture.
            let edge = random(i, seed + 390)
            let along = 0.8 * wander(t * 0.5 + 0.31 * Double(i), own) + (random(i, own + 1) - 0.5) * 0.6
            let depth = 0.08 - 0.18 * wander(t * 0.8 + 0.5, own + 2) - 0.05 * wander(t * 2.1, own + 3)
            let upright = edge < 0.8
            let sign = edge < 0.4 || edge > 0.9 ? 1.0 : -1.0
            let center = upright
                ? (x: sign * (aspect / 2 + depth), y: along)
                : (x: along * aspect, y: sign * (0.5 + depth))
            let pulse = 0.5 + 0.9 * wander(t * 0.9 + 0.23 * Double(i), own + 4) + 0.25 * wander(t * 3.1, own + 5)
            // The first is always there, so the effect is never gone altogether.
            let floor = i == 0 ? 0.45 : 0
            return Leak(
                x: center.x, y: center.y,
                angle: (upright ? .pi / 2 : 0) + 0.5 * wander(t * 0.4, own + 6) + (random(i, own + 7) - 0.5) * 0.7,
                length: (0.45 + 0.5 * random(i, own + 8) + 0.15 * wander(t * 0.7, own + 9)) * larger,
                width: (0.10 + 0.16 * random(i, own + 10) + 0.05 * wander(t * 1.1, own + 11)) * larger,
                strength: 1.9 * amount * min(max(pulse, floor), 1.4) * (0.6 + 0.6 * random(i, own + 12)))
        }
    }
}
