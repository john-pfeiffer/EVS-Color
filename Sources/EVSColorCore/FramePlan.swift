import Foundation

// The part of drawing a frame that does not depend on the graphics system: where the
// picture goes, what the shaders are told, and in how many steps. The Metal renderer on
// the Mac and the Direct3D renderer on Windows both work from this.

/// Where the picture sits in the render target.
public struct ViewTransform: Equatable {
    /// Target pixels per picture pixel.
    public var scale: Double
    /// Target pixel position of the picture's top-left corner.
    public var originX: Double
    public var originY: Double

    public init(scale: Double, originX: Double, originY: Double) {
        self.scale = scale
        self.originX = originX
        self.originY = originY
    }

    /// The picture filling a target of exactly its own display size.
    public static let identity = ViewTransform(scale: 1, originX: 0, originY: 0)

    /// Scale and centre a picture inside a target, leaving `padding` pixels around it.
    public static func fit(imageWidth: Int, imageHeight: Int, targetWidth: Double, targetHeight: Double, padding: Double = 0) -> ViewTransform {
        let availW = max(targetWidth - padding * 2, 1), availH = max(targetHeight - padding * 2, 1)
        let s = min(availW / Double(max(imageWidth, 1)), availH / Double(max(imageHeight, 1)))
        return ViewTransform(
            scale: s,
            originX: (targetWidth - Double(imageWidth) * s) / 2,
            originY: (targetHeight - Double(imageHeight) * s) / 2)
    }
}

public struct FrameOptions {
    public var settings: GradeSettings
    /// Show the source without the grade (before/after).
    public var bypass = false
    /// Mask whose coverage is drawn over the picture.
    public var overlayMask: UUID?
    /// Keeps the camera still, whatever shakes it: to work on a mask, whose handles belong
    /// to the picture.
    public var holdStill = false
    /// Seconds from the start of the clip to this frame, or nil for a photo. Everything
    /// that changes from frame to frame follows from it, so a frame looks the same in the
    /// viewer and in the exported file.
    public var time: Double?
    /// Seconds on the clock when this frame is shown, where a change of speed makes that
    /// another time than `time`. What moves by itself (a shaking camera, dirt, a glitch,
    /// grain) goes by the clock, so slow motion does not slow it down as well. Nil when
    /// the clip plays as it was shot.
    public var played: Double?
    /// Amplitude of the output dither: about one code value of the target.
    public var ditherAmplitude: Float = 1.0 / 1023.0
    /// Grey level around the picture.
    public var background: Float = 0.11
    public var wantsHistogram = false

    public init(settings: GradeSettings) {
        self.settings = settings
    }

    /// The time to work out movement from: also for a photo, or a frame whose time is unknown.
    public var moment: Double {
        guard let time = played ?? time, time.isFinite else { return 0 }
        return max(time, 0)
    }

    /// A whole number of its own for every frame of a clip.
    public var frameNumber: Int {
        Int((moment * 1000).rounded()) % 1_000_000
    }
}

/// Luma and RGB histograms of the graded frame, 256 bins each, normalised to 0…1.
public struct Histogram: Equatable {
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]
    public var luma: [Float]

    public static let empty = Histogram(
        red: [Float](repeating: 0, count: 256), green: [Float](repeating: 0, count: 256),
        blue: [Float](repeating: 0, count: 256), luma: [Float](repeating: 0, count: 256))

    /// The histogram of a picture of half-float RGBA pixels.
    public static func of(halfPixels: UnsafeBufferPointer<UInt16>) -> Histogram {
        var r = [Float](repeating: 0, count: 256), g = r, b = r, l = r
        let count = halfPixels.count / 4
        for i in 0..<count {
            let pr = HalfFloat.toFloat(halfPixels[i * 4])
            let pg = HalfFloat.toFloat(halfPixels[i * 4 + 1])
            let pb = HalfFloat.toFloat(halfPixels[i * 4 + 2])
            let luma = pr * 0.2126 + pg * 0.7152 + pb * 0.0722
            r[min(max(Int(pr * 255 + 0.5), 0), 255)] += 1
            g[min(max(Int(pg * 255 + 0.5), 0), 255)] += 1
            b[min(max(Int(pb * 255 + 0.5), 0), 255)] += 1
            l[min(max(Int(luma * 255 + 0.5), 0), 255)] += 1
        }
        // Normalise against the tallest interior bin so a clipped spike at either end
        // does not flatten everything else.
        var peak: Float = 1
        for i in 1..<255 { peak = max(peak, r[i], g[i], b[i], l[i]) }
        let s = 1 / peak
        func norm(_ a: [Float]) -> [Float] { a.map { min($0 * s, 1) } }
        return Histogram(red: norm(r), green: norm(g), blue: norm(b), luma: norm(l))
    }
}

/// A frame of source picture without its pixels: what a renderer has to know to place
/// and convert it.
public struct FrameShape: Equatable {
    /// How a frame in Y′CbCr becomes R′G′B′.
    public struct YUV: Equatable {
        public var rows: [Vec4]
        public var chromaOffset: SIMD2<Float>

        public init(rows: [Vec4], chromaOffset: SIMD2<Float>) {
            self.rows = rows
            self.chromaOffset = chromaOffset
        }
    }

    /// Stored size of the frame, before any rotation flag is applied.
    public var storedWidth: Int
    public var storedHeight: Int
    /// Clockwise quarter turns needed to display the frame upright.
    public var quarterTurns: Int
    public var primaries: Primaries
    /// Nil for a frame that is R′G′B′ already.
    public var yuv: YUV?

    public init(storedWidth: Int, storedHeight: Int, quarterTurns: Int = 0, primaries: Primaries = .rec709, yuv: YUV? = nil) {
        self.storedWidth = storedWidth
        self.storedHeight = storedHeight
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.primaries = primaries
        self.yuv = yuv
    }

    /// Size of the picture as it is displayed.
    public var displayWidth: Int { quarterTurns % 2 == 1 ? storedHeight : storedWidth }
    public var displayHeight: Int { quarterTurns % 2 == 1 ? storedWidth : storedHeight }
    public var aspect: Float { Float(displayWidth) / Float(max(displayHeight, 1)) }
}

public enum FramePlan {
    /// Longest side of the buffer the blur and glow effects are built from.
    public static let effectsBufferSize = 960

    /// Deepest pyramid level the effects sample (the blur blends levels 6 and 7).
    public static let maxPyramidLevel = 7

    /// Size of the effects buffer for a picture of the given display size.
    public static func effectsSize(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        let longest = max(displayWidth, displayHeight, 1)
        let s = min(1.0, Double(effectsBufferSize) / Double(longest))
        return (max(Int((Double(displayWidth) * s).rounded()), 1), max(Int((Double(displayHeight) * s).rounded()), 1))
    }

    /// What moves by itself, at this moment of the clip. A photo has no time: the camera
    /// stands still, and a glitch shows in full.
    static func addMotion(to u: inout GradeUniforms, options: FrameOptions, aspect: Double) {
        let s = options.settings
        let time = options.moment
        if options.time != nil, !options.holdStill, s.shake.isOn || s.film.isOn {
            let pose = EffectMotion.pose(s, at: time)
            let shown = EffectMotion.crop(for: EffectMotion.furthest(s), aspect: aspect)
            u[.poseA] = Vec4(Float(pose.x), Float(pose.y), Float(cos(pose.angle) * shown), Float(sin(pose.angle) * shown))
            u[.poseB] = Vec4(1, 0, 0, 0)
        }
        u[.filmA] = Vec4(
            options.time == nil ? 0 : Float(EffectMotion.flicker(s.film, at: time)),
            Float(EffectMotion.filmMarks(s.film, at: time, aspect: aspect).count),
            Float(EffectMotion.leaks(s.leaks, at: time, aspect: aspect).count), 0)
        if s.glitch.isOn {
            let burst = options.time == nil
                ? EffectMotion.Burst(strength: 0.8, pattern: 7919 * Int(s.glitch.variation.rounded()) % 100_003)
                : EffectMotion.burst(s.glitch, at: time)
            let amount = s.glitch.amount / 100
            u[.glitchA] = Vec4(
                Float(burst.strength * pow(amount, 0.8)), Float(burst.pattern),
                Float(GlitchStyle.allCases.firstIndex(of: s.glitch.style) ?? 0), Float(amount))
            // Kept small enough for the shader's single precision.
            u[.glitchB] = Vec4(
                Float(time.truncatingRemainder(dividingBy: 1000)), Float(options.frameNumber),
                Float((s.glitch.variation.rounded() * 0.618).truncatingRemainder(dividingBy: 1)),
                Float(EffectMotion.scale(s.glitch.size)))
        }
    }

    /// The dirt on the film, three rows of numbers for each mark, and then the leaks, two
    /// rows each.
    public static func marks(_ options: FrameOptions, aspect: Double) -> [Vec4] {
        let time = options.moment
        var rows: [Vec4] = []
        for m in EffectMotion.filmMarks(options.settings.film, at: time, aspect: aspect) {
            rows.append(Vec4(Float(m.x), Float(m.y), Float(m.size), Float(m.angle)))
            rows.append(Vec4(Float(m.kind.rawValue), Float(m.bend), Float(m.strength), Float(m.seed)))
            rows.append(Vec4(Float(m.width), Float(m.tone), 0, 0))
        }
        for (i, l) in EffectMotion.leaks(options.settings.leaks, at: time, aspect: aspect).enumerated() {
            rows.append(Vec4(Float(l.x), Float(l.y), Float(cos(l.angle)), Float(sin(l.angle))))
            rows.append(Vec4(Float(1 / l.length), Float(1 / l.width), Float(l.strength), Float(i) * 2.4 + Float(options.settings.leaks.variation.rounded())))
        }
        return rows
    }

    /// Time the shutter is open, for the blur of a camera shake.
    public static let shutter = 1.0 / 60

    /// Builds the complete uniform block for a frame.
    public static func uniforms(for source: FrameShape, options: FrameOptions, view: ViewTransform,
                                effectsSize: (width: Int, height: Int), techLUT: LUTInfo?, lookLUT: LUTInfo?) -> GradeUniforms {
        let context = GradeContext(
            aspect: source.aspect, sourcePrimaries: source.primaries,
            techLUT: techLUT, lookLUT: lookLUT)
        var u = GradeUniforms.make(settings: options.settings, context: context, overlayMask: options.overlayMask)

        var frameA = u[.frameA]
        frameA.y = options.bypass ? 1 : 0
        var chromaOffset = SIMD2<Float>(0, 0)
        if let yuv = source.yuv {
            frameA.z = 1
            u[.yuvR] = yuv.rows[0]
            u[.yuvG] = yuv.rows[1]
            u[.yuvB] = yuv.rows[2]
            chromaOffset = yuv.chromaOffset
        } else {
            frameA.z = 0
        }
        u[.frameA] = frameA

        let dw = Double(source.displayWidth), dh = Double(source.displayHeight)
        let sx = 1 / (dw * view.scale), sy = 1 / (dh * view.scale)
        u[.viewA] = Vec4(Float(sx), Float(sy), Float(-view.originX * sx), Float(-view.originY * sy))
        u[.imageSize] = Vec4(Float(source.storedWidth), Float(source.storedHeight),
                             1 / Float(source.storedWidth), 1 / Float(source.storedHeight))
        u[.smallSize] = Vec4(Float(effectsSize.width), Float(effectsSize.height),
                             1 / Float(effectsSize.width), 1 / Float(effectsSize.height))
        // The grain moves on by whole grains, few enough that positions stay exact.
        var grain = u[.grainA]
        grain.z = Float(options.frameNumber % 1021)
        grain.w = options.ditherAmplitude
        u[.grainA] = grain
        // Noise keeps its size against the picture, whatever the resolution.
        var noise = u[.noiseA]
        noise.y *= Float(max(dh / 1080, 1))
        noise.w = Float(options.frameNumber)
        u[.noiseA] = noise
        u[.noiseB] = Vec4(Float(1 / max(view.scale, 1e-6)), 0, 0, 0)
        if !options.bypass {
            addMotion(to: &u, options: options, aspect: Double(source.aspect))
        }
        u[.outA] = Vec4(options.background, chromaOffset.x, chromaOffset.y, Float(source.quarterTurns))
        return u
    }

    /// The grid a prepared picture is drawn on.
    public struct StageGrid: Equatable {
        public var width: Int
        public var height: Int
        /// Pixel of the prepared texture → picture uv, like `viewA`.
        public var view: Vec4
        /// Picture uv → uv in the prepared texture, like `stageMap`.
        public var map: Vec4

        /// A picture shown smaller than it is gets prepared on the target's own pixels, so
        /// reading it back changes nothing. Zoomed in, it is prepared at its own size.
        public init(source: FrameShape, view: ViewTransform) {
            let dw = Double(source.displayWidth), dh = Double(source.displayHeight)
            guard view.scale < 1 || view.originX != 0 || view.originY != 0, view.scale <= 1 else {
                width = source.displayWidth
                height = source.displayHeight
                self.view = Vec4(Float(1 / dw), Float(1 / dh), 0, 0)
                map = Vec4(1, 1, 0, 0)
                return
            }
            let w = dw * view.scale, h = dh * view.scale
            let left = view.originX - view.originX.rounded(.down), top = view.originY - view.originY.rounded(.down)
            width = max(Int((left + w - 0.001).rounded(.up)), 1)
            height = max(Int((top + h - 0.001).rounded(.up)), 1)
            self.view = Vec4(Float(1 / w), Float(1 / h), Float(-left / w), Float(-top / h))
            map = Vec4(Float(w / Double(width)), Float(h / Double(height)), Float(left / Double(width)), Float(top / Double(height)))
        }
    }

    /// Passes of eight samples each that a blur takes to be smooth, when it moves the
    /// picture by at most `reach` pixels.
    public static func blurPasses(reach: Double) -> Int {
        reach <= 8 ? 1 : reach <= 64 ? 2 : reach <= 800 ? 3 : 4
    }

    /// One smooth blur along a movement, in a number of passes.
    public struct Smear {
        /// What the shader gets as `blurA` and `blurB`.
        public var a: Vec4
        public var b: Vec4
        public var travel: Double
        public var passes: Int

        public init(a: Vec4, b: Vec4, travel: Double, passes: Int) {
            self.a = a
            self.b = b
            self.travel = travel
            self.passes = passes
        }
    }

    /// The blur a shaken camera leaves in this frame: how far it moves while the shutter
    /// is open. Nil when that is less than a pixel.
    public static func shakeSmear(_ options: FrameOptions, aspect: Double, height: Double) -> Smear? {
        let shake = options.settings.shake
        guard shake.isOn, !options.holdStill, options.time != nil else { return nil }
        let time = options.moment
        let half = shutter / 2
        let from = EffectMotion.shake(shake, at: time - half), to = EffectMotion.shake(shake, at: time + half)
        let shown = EffectMotion.crop(for: EffectMotion.furthest(options.settings), aspect: aspect)
        let x = (to.x - from.x) / shown, y = (to.y - from.y) / shown, turn = to.angle - from.angle
        let reach = ((x * x + y * y).squareRoot() + abs(turn) * 0.5 * (aspect * aspect + 1).squareRoot()) * height
        guard reach > 0.75 else { return nil }
        return Smear(a: Vec4(0.5, 0.5, 3, 0), b: Vec4(Float(x), Float(y), Float(turn), 0), travel: 1,
                     passes: blurPasses(reach: reach))
    }

    /// The furthest any point is from the still point of a blur, in picture heights: what
    /// its travel is multiplied by to give a distance.
    public static func blurReach(_ blur: BlurSettings, aspect: Double) -> Double {
        guard blur.style.hasCenter else { return 1 }
        let x = max(abs(blur.centerX), abs(1 - blur.centerX)) * aspect
        let y = max(abs(blur.centerY), abs(1 - blur.centerY))
        return (x * x + y * y).squareRoot()
    }

    /// Times of the earlier frames an echo shows.
    public static func echoTimes(_ echo: EchoSettings, at time: Double) -> [Double] {
        (1...echo.copyCount).map { time - Double($0) * echo.interval }
    }

    /// Longest time between two frames that still counts as the clip simply running on.
    public static let longestStep = 0.07
}
