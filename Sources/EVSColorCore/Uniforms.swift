import Foundation

/// The named float4 slots of the uniform block shared by every shader pass.
///
/// The Metal struct is generated from this enum (`GradeUniforms.metalStructSource`),
/// so the Swift packing code and the shader can never disagree about layout.
public enum UniformSlot: Int, CaseIterable {
    /// Columns of the pre-conversion matrix (exposure × white balance × gamut).
    case preM0, preM1, preM2
    /// x: input profile, y: conversion mode, z: highlight roll-off white point, w: technical LUT on.
    case inputA
    /// Built-in tone curve — x: contrast exponent, y: S, z: m, w: hue-preserving mix.
    case toneA
    /// x: technical LUT size, y: look LUT size, z: look intensity, w: the colour mixer is on.
    case lutA
    case techDomMin, techDomScale, lookDomMin, lookDomScale
    /// x: contrast exponent, y: blacks, z: whites, w: shadows.
    case basicA
    /// x: highlights, y: saturation, z: vibrance, w: mask count.
    case basicB
    case lift, invGamma, gain
    /// x: image aspect (w/h), y: bypass grade, z: source is Y′CbCr, w: mask overlay index (−1 = off).
    case frameA
    /// Y′CbCr → R′G′B′ rows (xyz · sample + w).
    case yuvR, yuvG, yuvB
    /// Output pixel → image uv: `uv = position.xy * viewA.xy + viewA.zw`.
    case viewA
    /// w, h, 1/w, 1/h of the source image and of the small effects buffer.
    case imageSize, smallSize
    /// x: amount, y: threshold, z: knee, w: pyramid centre level (which the haze pass
    /// borrows for its own).
    case glowA
    /// x: max blur radius (fraction of image height), y: falloff centre, z: falloff half-width.
    case blurVigA
    /// x: amount, y: falloff centre, z: falloff half-width.
    case vigA
    /// x: amount, y: grain size in source pixels, z: per-frame seed, w: dither amplitude.
    case grainA
    /// x: background grey, y/z: chroma sample offset in uv, w: source orientation (quarter turns clockwise).
    case outA
    /// x: straighten the lens, y: points along each side of the lens table.
    case lensA
    /// Where the main pass starts — x: 0 the file, 1 a prepared source, 2 a prepared
    /// picture; y: 1 when it stops after the grade, to prepare a picture; z: 1 when it
    /// stops before the noise, to finish a picture for the glitch pass.
    case stageA
    /// Picture uv → uv in the prepared texture: `uv * xy + zw`.
    case stageMap
    /// w, h, 1/w, 1/h of the prepared texture.
    case stageSize
    /// Blur — x/y: centre, z: style, w: travel from one sample to the next.
    case blurA
    /// Directional blur — x/y: its direction in picture heights, z: turn on the way, for
    /// the blur of a camera shake.
    case blurB
    /// x: copies in the echo; their weights follow, and w of `echoB` is 1 / the sum of all.
    case echoA, echoB
    /// x: amount, y: pyramid centre level, z: spread over the levels.
    case hazeA
    /// x: how far the colours part, in picture heights, y: style.
    case splitA
    /// x: amount, y: size in source pixels, z: colour, w: number of the frame.
    case noiseA
    /// x: source pixels per output pixel.
    case noiseB
    /// The camera — x/y: where it points, in picture heights from the middle, z/w: cosine
    /// and sine of its turn, times the part of the picture shown.
    case poseA
    /// x: the camera has moved.
    case poseB
    /// Old film and light leaks — x: brightness in stops, y: marks, z: leaks.
    case filmA
    /// Glitch — x: strength now, y: pattern, z: style, w: amount.
    case glitchA
    /// x: seconds, y: number of the frame, z: where the crease starts, w: how many times
    /// larger than usual the blocks and lines are.
    case glitchB
    /// R′G′B′ → Y′, Cb, Cr sample rows (xyz · rgb + w), used when rendering for export.
    case toY, toCb, toCr
}

/// Conversion modes as seen by the shader (`inputA.y`).
public enum ShaderMode: Int {
    case standard = 0
    case logBuiltIn = 1
    case logLUT = 2
    /// Linear light through `LogCurves.shaper`, then the conversion LUT: a developed
    /// raw file and its Picture Control.
    case sceneLUT = 3
}

public struct LUTInfo: Equatable {
    public var size: Int
    public var domainMin: Vec3
    public var domainScale: Vec3

    public init(_ lut: CubeLUT) {
        size = lut.size
        domainMin = lut.domainMin
        domainScale = lut.domainInvRange
    }
}

/// Facts about the media that the grade depends on but that are not user settings.
public struct GradeContext: Equatable {
    /// Image width / height.
    public var aspect: Float
    /// Primaries the file is tagged with; used when the input gamut is "Auto".
    public var sourcePrimaries: Primaries
    public var techLUT: LUTInfo?
    public var lookLUT: LUTInfo?

    public init(aspect: Float = 16.0 / 9.0, sourcePrimaries: Primaries = .rec709,
                techLUT: LUTInfo? = nil, lookLUT: LUTInfo? = nil) {
        self.aspect = aspect
        self.sourcePrimaries = sourcePrimaries
        self.techLUT = techLUT
        self.lookLUT = lookLUT
    }
}

/// Constants of the built-in log → Rec.709 tone curve.
///
/// `y = m · xᶜ / (xᶜ + S)` in linear light, solved so that scene mid grey (0.18) lands
/// on `midOut` and `white` reaches 1.0, followed by a 1/2.4 display gamma.
public struct FilmicCurve {
    public var contrast: Double = 1.4
    public var midOut: Double = 0.14
    public var white: Double = 8.0
    /// 0 = per-channel curve (filmic desaturation of bright colours), 1 = hue-preserving.
    public var huePreserve: Double = 0.4

    public init() {}

    /// The curve for a camera profile: its white point is the level where that
    /// profile's encoding clips, so a clipped highlight always reaches display white.
    public init(profile: InputProfile) {
        if profile == .nikonRaw {
            // The nearest this curve comes to the camera's own. Only seen for the moment
            // it takes to build the Picture Control's LUT.
            contrast = 1.78
            white = Double(RawDevelop.sceneWhite)
            huePreserve = 0
            return
        }
        let clip = Double(LogCurves.decode(1.0, profile)) * profile.sceneScale
        white = min(max(clip, 1.0), 64.0)
    }

    public var uniform: Vec4 {
        let a = pow(0.18, contrast)
        let w = pow(white, contrast)
        let s = a * w * (1 - midOut) / (midOut * w - a)
        let m = (w + s) / w
        return Vec4(Float(contrast), Float(s), Float(m), Float(huePreserve))
    }
}

public struct GradeUniforms: Equatable {
    public static let maskSlots = 5
    /// The named slots, then the masks, then the colour mixer's table.
    private static let mixerStart = UniformSlot.allCases.count + GradeSettings.maxMasks * maskSlots
    public static let slotCount = mixerStart + ColorMixer.tableSize
    public static let byteCount = slotCount * 16

    public var values: [Vec4]

    public init() {
        values = [Vec4](repeating: Vec4(repeating: 0), count: GradeUniforms.slotCount)
    }

    public subscript(slot: UniformSlot) -> Vec4 {
        get { values[slot.rawValue] }
        set { values[slot.rawValue] = newValue }
    }

    public func mask(_ index: Int, _ part: Int) -> Vec4 {
        values[UniformSlot.allCases.count + index * GradeUniforms.maskSlots + part]
    }

    public mutating func setMask(_ index: Int, _ part: Int, _ v: Vec4) {
        values[UniformSlot.allCases.count + index * GradeUniforms.maskSlots + part] = v
    }

    /// The colour mixer's table: one point for every 30° of hue.
    public var mixer: [Vec4] {
        get { Array(values[GradeUniforms.mixerStart..<(GradeUniforms.mixerStart + ColorMixer.tableSize)]) }
        set {
            for (i, v) in newValue.prefix(ColorMixer.tableSize).enumerated() {
                values[GradeUniforms.mixerStart + i] = v
            }
        }
    }

    /// Metal declaration of the uniform block, generated from `UniformSlot`.
    public static var metalStructSource: String {
        var s = "struct MaskU {\n    float4 m0;\n    float4 m1;\n    float4 m2;\n    float4 m3;\n    float4 m4;\n};\n\n"
        s += "struct Uniforms {\n"
        for slot in UniformSlot.allCases {
            s += "    float4 \(slot);\n"
        }
        s += "    MaskU masks[\(GradeSettings.maxMasks)];\n"
        s += "    float4 mixer[\(ColorMixer.tableSize)];\n};\n"
        return s
    }

    // MARK: - Packing

    /// Pivot of the contrast curve: mid grey in display code values.
    public static let contrastPivot: Float = 0.435

    /// Luma-neutral RGB tint for a colour wheel position.
    static func wheelTint(_ w: ColorWheel) -> Vec3 {
        let x = Float(w.x), y = Float(w.y)
        let h = Float(0.8660254)
        var t = Vec3(x, -0.5 * x + h * y, -0.5 * x - h * y)
        t -= Vec3(repeating: dot3(t, lumaWeights))
        return t
    }

    /// Display-domain RGB multiplier for a local exposure / white-balance tweak.
    static func localGain(exposure: Double, temperature: Double, tint: Double) -> Vec3 {
        let wb = ColorMath.whiteBalance(temperature: temperature, tint: tint, primaries: .rec709)
        let g = wb.apply([1, 1, 1])
        let e = pow(2.0, exposure)
        // Gain is defined in linear light; the pixels are gamma-encoded, so fold the
        // gamma into the multiplier.
        let inv = 1.0 / Double(LogCurves.standardGamma)
        return Vec3(Float(pow(max(g[0] * e, 0), inv)), Float(pow(max(g[1] * e, 0), inv)), Float(pow(max(g[2] * e, 0), inv)))
    }

    /// Gamut the footage is assumed to be in.
    public static func resolvedPrimaries(_ input: InputSettings, context: GradeContext) -> Primaries {
        switch input.gamut {
        case .rec709: return .rec709
        case .rec2020: return .rec2020
        case .auto:
            switch input.profile {
            case .standard, .nikonRaw: return .rec709
            case .fLog, .fLog2: return .rec2020
            case .gpLog, .goProFlat: return context.sourcePrimaries
            }
        }
    }

    /// Fills every slot that depends only on the grade and the media. The renderer
    /// adds the per-frame slots (view transform, sizes, Y′CbCr rows) afterwards.
    ///
    /// `overlayMask` is the mask whose coverage should be drawn over the picture (the
    /// one being edited); it is packed even if it has no adjustment yet.
    public static func make(settings s: GradeSettings, context: GradeContext, overlayMask: UUID? = nil) -> GradeUniforms {
        var u = GradeUniforms()

        // --- Input / conversion ---------------------------------------------------
        let profile = s.input.profile
        // A raw file's LUT is its Picture Control, with the chosen conversion LUT behind
        // it if there is one: it is used whatever the conversion is set to.
        let wantsLUT = (s.input.conversion == .lut || profile == .nikonRaw) && context.techLUT != nil
        let mode: ShaderMode
        if profile == .nikonRaw {
            mode = wantsLUT ? .sceneLUT : .logBuiltIn
        } else if !profile.isLog {
            mode = .standard
        } else {
            mode = wantsLUT ? .logLUT : .logBuiltIn
        }
        let gamut = resolvedPrimaries(s.input, context: context)
        let gain = pow(2.0, s.basic.exposure)
        var pre = ColorMath.whiteBalance(temperature: s.basic.temperature, tint: s.basic.tint, primaries: gamut) * gain
        if mode == .logBuiltIn || mode == .sceneLUT {
            pre = ColorMath.convert(from: gamut, to: .rec709) * pre * profile.sceneScale
        }
        u[.preM0] = pre.column(0)
        u[.preM1] = pre.column(1)
        u[.preM2] = pre.column(2)

        // Highlight roll-off for standard footage: the brightest value the matrix can
        // produce from an in-range pixel becomes the white point of the shoulder.
        var peak = 1.0
        for r in 0..<3 {
            var sum = 0.0
            for c in 0..<3 { sum += max(pre[r, c], 0) }
            peak = max(peak, sum)
        }
        let knee = Double(rolloffKnee)
        let rolloffT = max((peak - knee) / (1 - knee), 1)
        u[.inputA] = Vec4(Float(profile.rawValue), Float(mode.rawValue), Float(rolloffT), wantsLUT ? 1 : 0)
        u[.toneA] = FilmicCurve(profile: profile).uniform

        // --- LUTs -----------------------------------------------------------------
        let look = s.look.lut != nil ? context.lookLUT : nil
        let lookIntensity = look != nil ? Float(s.look.intensity / 100) : 0
        u[.lutA] = Vec4(wantsLUT ? Float(context.techLUT!.size) : 0, Float(look?.size ?? 0), lookIntensity, s.mixer.isNeutral ? 0 : 1)
        if !s.mixer.isNeutral {
            u.mixer = ColorMixer.table(s.mixer)
        }
        if wantsLUT, let t = context.techLUT {
            u[.techDomMin] = Vec4(t.domainMin, 0)
            u[.techDomScale] = Vec4(t.domainScale, 0)
        }
        if let l = look {
            u[.lookDomMin] = Vec4(l.domainMin, 0)
            u[.lookDomScale] = Vec4(l.domainScale, 0)
        }

        // --- Display-referred primaries ---------------------------------------------
        let b = s.basic
        u[.basicA] = Vec4(
            Float(pow(2.0, b.contrast / 100)),
            Float(b.blacks / 100 * 0.15),
            Float(b.whites / 100 * 0.15),
            Float(b.shadows / 100 * 1.2))
        let enabledMasks = s.masks
            .filter { $0.hasEffect || ($0.enabled && $0.id == overlayMask) }
            .prefix(GradeSettings.maxMasks)
        u[.basicB] = Vec4(
            Float(b.highlights / 100 * 1.2),
            Float(1 + b.saturation / 100),
            Float(b.vibrance / 100),
            Float(enabledMasks.count))

        let w = s.wheels
        let lift = wheelTint(w.shadows) * 0.25 + Vec3(repeating: Float(w.shadows.level / 100 * 0.25))
        let gainV = Vec3(repeating: 1) + wheelTint(w.highlights) * 0.5 + Vec3(repeating: Float(w.highlights.level / 100 * 0.5))
        let gammaLog = wheelTint(w.midtones) * 0.8 + Vec3(repeating: Float(w.midtones.level / 100 * 0.8))
        u[.lift] = Vec4(lift, 0)
        u[.gain] = Vec4(gainV, 0)
        u[.invGamma] = Vec4(powf(2, -gammaLog.x), powf(2, -gammaLog.y), powf(2, -gammaLog.z), 0)

        var overlayIndex: Float = -1
        if let id = overlayMask, let i = enabledMasks.firstIndex(where: { $0.id == id }) {
            overlayIndex = Float(enabledMasks.distance(from: enabledMasks.startIndex, to: i))
        }
        u[.frameA] = Vec4(context.aspect, 0, 0, overlayIndex)

        // --- Masks ------------------------------------------------------------------
        for (i, m) in enabledMasks.enumerated() {
            let rad = m.rotation * .pi / 180
            u.setMask(i, 0, Vec4(Float(m.centerX), Float(m.centerY), Float(cos(rad)), Float(sin(rad))))
            let type: Float
            switch m.shape {
            case .none: type = 0
            case .radial: type = 1
            case .linear: type = 2
            }
            u.setMask(i, 1, Vec4(
                Float(1 / max(m.radiusX, 0.001)),
                Float(1 / max(m.radiusY, 0.001)),
                Float(min(max(m.feather / 100, 0.001), 1)),
                type))
            u.setMask(i, 2, Vec4(
                Float(m.lumaLow / 100),
                Float(m.lumaHigh / 100),
                Float(max(m.lumaSoftness / 100, 0.0001)),
                m.lumaEnabled ? 1 : 0))
            u.setMask(i, 3, Vec4(
                m.invert ? 1 : 0,
                Float(m.strength / 100),
                Float(pow(2.0, m.contrast / 100)),
                Float(1 + m.saturation / 100)))
            u.setMask(i, 4, Vec4(localGain(exposure: m.exposure, temperature: m.temperature, tint: m.tint), 1))
        }

        // --- Effects ----------------------------------------------------------------
        // One that is off keeps an amount of 0, which is what the shader looks at.
        let blur = s.blur
        let angle = blur.angle * .pi / 180
        u[.blurA] = Vec4(Float(blur.centerX), Float(blur.centerY), Float(BlurStyle.allCases.firstIndex(of: blur.style) ?? 0), 0)
        u[.blurB] = Vec4(Float(cos(angle)), Float(-sin(angle)), 0, 0)
        u[.glowA] = Vec4(
            s.glow.isOn ? Float(s.glow.amount / 100) : 0,
            Float(s.glow.threshold / 100),
            0.15,
            Float(1 + s.glow.radius / 100 * 4))
        u[.hazeA] = Vec4(
            s.haze.isOn ? Float(s.haze.amount / 100 * 0.75) : 0,
            Float(1.5 + s.haze.size / 100 * 4),
            1.8,
            0)
        u[.blurVigA] = Vec4(
            s.blurVignette.isOn ? Float(s.blurVignette.amount / 100 * 0.03) : 0,
            Float(0.2 + s.blurVignette.size / 100),
            Float(0.03 + s.blurVignette.feather / 100 * 0.57),
            0)
        u[.vigA] = Vec4(
            s.vignette.isOn ? Float(s.vignette.amount / 100) : 0,
            Float(0.2 + s.vignette.size / 100),
            Float(0.03 + s.vignette.feather / 100 * 0.57),
            0)
        u[.splitA] = Vec4(
            s.colorSplit.isOn ? Float(pow(s.colorSplit.amount / 100, 1.5) * 0.045) : 0,
            Float(ColorSplitStyle.allCases.firstIndex(of: s.colorSplit.style) ?? 0),
            0,
            0)
        u[.noiseA] = Vec4(
            s.noise.isOn ? Float(pow(s.noise.amount / 100, 1.4) * 0.13) : 0,
            Float(0.8 + s.noise.size / 100 * 3.2),
            Float(s.noise.color / 100),
            0)
        u[.grainA] = Vec4(
            s.grain.isOn ? Float(s.grain.amount / 100 * 0.12) : 0,
            Float(1 + s.grain.size / 100 * 3),
            0,
            0)
        return u
    }

    /// Linear-light level where the standard-footage highlight shoulder begins.
    public static let rolloffKnee: Float = 0.5

    /// Raw bytes, ready for `setFragmentBytes`.
    public func withBytes<R>(_ body: (UnsafeRawBufferPointer) -> R) -> R {
        values.withUnsafeBytes(body)
    }
}
