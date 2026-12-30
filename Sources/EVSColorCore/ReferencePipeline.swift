import Foundation

/// CPU reference of the per-pixel grade.
///
/// This mirrors `evs_grade` in the Metal shader function for function. It exists so the
/// colour math can be tested and tuned without a GPU, and so GPU output can be checked
/// against it. If you change one, change the other.
public struct ReferencePipeline {
    public var u: GradeUniforms
    public var techLUT: CubeLUT?
    public var lookLUT: CubeLUT?

    public init(uniforms: GradeUniforms, techLUT: CubeLUT? = nil, lookLUT: CubeLUT? = nil) {
        self.u = uniforms
        self.techLUT = techLUT
        self.lookLUT = lookLUT
    }

    public init(settings: GradeSettings, aspect: Float = 16.0 / 9.0, sourcePrimaries: Primaries = .rec709,
                techLUT: CubeLUT? = nil, lookLUT: CubeLUT? = nil) {
        let context = GradeContext(
            aspect: aspect, sourcePrimaries: sourcePrimaries,
            techLUT: techLUT.map(LUTInfo.init), lookLUT: lookLUT.map(LUTInfo.init))
        self.init(uniforms: GradeUniforms.make(settings: settings, context: context), techLUT: techLUT, lookLUT: lookLUT)
    }

    // MARK: Building blocks (same names as the shader)

    public static func rolloff(_ x: Float, _ whitePoint: Float) -> Float {
        let k = GradeUniforms.rolloffKnee
        if whitePoint <= 1.0001 || x <= k { return x }
        let t = (x - k) / (1 - k)
        let f = t * (1 + t / (whitePoint * whitePoint)) / (1 + t)
        return k + (1 - k) * f
    }

    public static func filmicCurve(_ x: Float, _ tone: Vec4) -> Float {
        let p = powf(max(x, 0), tone.x)
        return tone.z * p / (p + tone.y)
    }

    public static func filmic(_ linIn: Vec3, _ tone: Vec4) -> Vec3 {
        var lin = linIn
        // Out-of-gamut colours: slide towards grey until no channel is negative,
        // keeping luminance and hue.
        let y = dot3(lin, lumaWeights)
        let mn = min(lin.x, min(lin.y, lin.z))
        if mn < 0 {
            if y <= 0 {
                lin = Vec3(repeating: 0)
            } else {
                lin = Vec3(repeating: y) + (lin - Vec3(repeating: y)) * (y / (y - mn))
            }
        }
        let perChannel = Vec3(filmicCurve(lin.x, tone), filmicCurve(lin.y, tone), filmicCurve(lin.z, tone))
        let peak = max(lin.x, max(lin.y, lin.z))
        var scaled = Vec3(repeating: 0)
        if peak > 1e-6 {
            scaled = lin * (filmicCurve(peak, tone) / peak)
        }
        let out = mix3(perChannel, scaled, tone.w)
        return pow3(saturate3(out), 1 / 2.4)
    }

    public static func sCurve(_ x: Float, _ k: Float) -> Float {
        let p = GradeUniforms.contrastPivot
        if x < p { return p * powf(x / p, k) }
        return 1 - (1 - p) * powf((1 - x) / (1 - p), k)
    }

    public static func sCurve(_ v: Vec3, _ k: Float) -> Vec3 {
        Vec3(sCurve(v.x, k), sCurve(v.y, k), sCurve(v.z, k))
    }

    func primaries(_ cIn: Vec3) -> Vec3 {
        var c = cIn
        let a = u[.basicA], b = u[.basicB]
        let one = Vec3(repeating: 1)

        // Blacks and whites: weighted towards their end of the range.
        let inv = one - c
        c += (inv * inv) * (inv * inv) * a.y
        c = saturate3(c)
        c += (c * c) * (c * c) * a.z
        c = saturate3(c)

        // Contrast around mid grey.
        c = ReferencePipeline.sCurve(c, a.x)

        // Shadows scale the distance from black, highlights the distance from white.
        let l = dot3(c, lumaWeights)
        let gs = powf(2, a.w * (1 - smoothstepf(0, 0.55, l)))
        let gh = powf(2, -b.x * smoothstepf(0.45, 1, l))
        c *= gs
        c = one - (one - c) * gh
        c = saturate3(c)

        // Colour wheels: lift / gamma / gain.
        let lift = u[.lift].xyz, gain = u[.gain].xyz, invGamma = u[.invGamma].xyz
        c = pow3(max3(gain * (c + lift * (one - c)), 0), invGamma)

        // Saturation and vibrance.
        let l2 = dot3(c, lumaWeights)
        let spread = max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z))
        let factor = b.y * (1 + b.z * (1 - saturatef(spread)))
        c = Vec3(repeating: l2) + (c - Vec3(repeating: l2)) * factor
        return saturate3(c)
    }

    /// Coverage (0…1) of mask `i` at `uv` for a pixel whose graded colour so far is `c`.
    /// This is the mask's shape and luminance range only; its strength is applied separately.
    public func maskCoverage(_ i: Int, uv: Vec2, color c: Vec3) -> Float {
        let m0 = u.mask(i, 0), m1 = u.mask(i, 1), m2 = u.mask(i, 2), m3 = u.mask(i, 3)
        let aspect = u[.frameA].x
        let px = (uv.x - m0.x) * aspect, py = uv.y - m0.y
        let qx = px * m0.z + py * m0.w
        let qy = -px * m0.w + py * m0.z
        var w: Float = 1
        let type = Int(m1.w + 0.5)
        if type == 1 {
            let dx = qx * m1.x, dy = qy * m1.y
            let d = (dx * dx + dy * dy).squareRoot()
            w = 1 - smoothstepf(1 - m1.z, 1, d)
        } else if type == 2 {
            w = 1 - smoothstepf(-0.5, 0.5, qy * m1.x)
        }
        if m3.x > 0.5 { w = 1 - w }
        if m2.w > 0.5 {
            let l = dot3(c, lumaWeights)
            w *= smoothstepf(m2.x - m2.z, m2.x, l) * (1 - smoothstepf(m2.y, m2.y + m2.z, l))
        }
        return w
    }

    func applyMasks(_ cIn: Vec3, uv: Vec2) -> Vec3 {
        var c = cIn
        let count = Int(u[.basicB].w + 0.5)
        for i in 0..<count {
            let m3 = u.mask(i, 3), m4 = u.mask(i, 4)
            let w = maskCoverage(i, uv: uv, color: c) * m3.y
            var a = saturate3(c * m4.xyz)
            a = ReferencePipeline.sCurve(a, m3.z)
            let l = dot3(a, lumaWeights)
            a = saturate3(Vec3(repeating: l) + (a - Vec3(repeating: l)) * m3.w)
            c = mix3(c, a, w)
        }
        return c
    }

    // MARK: The grade

    /// `src` is the pixel as the camera encoded it (R′G′B′); `uv` is its position
    /// with (0, 0) at the top-left. Returns display-ready Rec.709 R′G′B′ in 0…1.
    public func grade(_ src: Vec3, uv: Vec2 = Vec2(0.5, 0.5)) -> Vec3 {
        let inputA = u[.inputA]
        let profile = InputProfile(rawValue: Int(inputA.x + 0.5)) ?? .standard
        let mode = Int(inputA.y + 0.5)

        // 1. Camera encoding → linear light.
        var lin = LogCurves.decode(src, profile)

        // 2. Exposure, white balance and (for the built-in conversion) gamut.
        lin = u[.preM0].xyz * lin.x + u[.preM1].xyz * lin.y + u[.preM2].xyz * lin.z

        // 3. Conversion to display-referred Rec.709.
        var c: Vec3
        if mode == ShaderMode.logBuiltIn.rawValue {
            c = ReferencePipeline.filmic(lin, u[.toneA])
        } else if mode == ShaderMode.logLUT.rawValue {
            c = LogCurves.encode(lin, profile)
        } else if mode == ShaderMode.sceneLUT.rawValue {
            c = LogCurves.shaper(lin)
        } else {
            let t = inputA.z
            let rolled = Vec3(ReferencePipeline.rolloff(lin.x, t), ReferencePipeline.rolloff(lin.y, t), ReferencePipeline.rolloff(lin.z, t))
            c = LogCurves.encode(rolled, .standard)
        }
        if inputA.w > 0.5, let lut = techLUT {
            c = lut.sample(c)
        }
        c = saturate3(c)

        // 4. Contrast, tone, wheels, saturation.
        c = primaries(c)

        // 4b. One colour at a time.
        if u[.lutA].w > 0.5 {
            c = ColorMixer.apply(c, table: u.mixer)
        }

        // 5. Local adjustments.
        c = applyMasks(c, uv: uv)

        // 6. Creative look.
        let lutA = u[.lutA]
        if lutA.y > 1.5, lutA.z > 0, let lut = lookLUT {
            c = mix3(c, saturate3(lut.sample(c)), lutA.z)
        }
        return c
    }
}

extension SIMD4 where Scalar == Float {
    @inlinable public var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
