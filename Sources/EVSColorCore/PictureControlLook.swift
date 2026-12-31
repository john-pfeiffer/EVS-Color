import Foundation

// How each Picture Control turns the light of a scene into a picture.
//
// Standard was fitted to the pictures a D300 and a D700 made themselves: each raw file
// holds the camera's own JPEG, and comparing the two gives the camera's tone curve and
// its colour. How much colour
// Neutral and Vivid have was measured the same way from a D3 and a D90 file. Their
// contrast, and Portrait, Landscape and the monochrome filters, follow Nikon's
// description of them and are this app's own values.

/// The tone curve of a Nikon camera of the D300's generation.
enum NikonTone {
    /// The first knot: this many stops under a full photosite. Knots are half a stop apart.
    static let firstStop = -11.0
    /// Display value (0…1, as in an sRGB file) at each knot.
    static let knots: [Double] = [
        0.00421, 0.00595, 0.00842, 0.01191, 0.01684, 0.02237, 0.03294, 0.04896, 0.06935, 0.09447, 0.12716, 0.17176,
        0.23029, 0.30181, 0.38635, 0.48058, 0.57356, 0.65960, 0.74003, 0.81402, 0.87958, 0.93682, 1.00000,
    ]

    /// Slope at each knot for a smooth curve that never turns back. It arrives at white
    /// level, without a corner.
    static let slopes: [Double] = {
        let n = knots.count
        var out = [Double](repeating: 0, count: n)
        for i in 0..<(n - 1) {
            let before = i > 0 ? knots[i] - knots[i - 1] : knots[1] - knots[0]
            let after = knots[i + 1] - knots[i]
            out[i] = before * after > 0 ? 2 * before * after / (before + after) : 0
        }
        return out
    }()

    /// Display value for light given as a share of a full photosite.
    static func curve(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let position = (log2(x) - firstStop) * 2
        // Under the first knot the curve runs straight into black.
        guard position > 0 else { return knots[0] * x / pow(2, firstStop) }
        let i = min(Int(position), knots.count - 2)
        let t = position - Double(i)
        let t2 = t * t, t3 = t2 * t
        return knots[i] * (2 * t3 - 3 * t2 + 1) + slopes[i] * (t3 - 2 * t2 + t)
            + knots[i + 1] * (3 * t2 - 2 * t3) + slopes[i + 1] * (t3 - t2)
    }

    /// The camera's colour: what it mixes into each channel before the curve, and how
    /// much it then spreads the channels apart again.
    static let mix = Mat3([
        0.4788, 0.3881, 0.1331,
        0.0125, 0.7975, 0.1900,
        0.0318, 0.2539, 0.7143,
    ])
    static let saturation = 1.818
    /// Bright colours are spread further: by this much more from `colourFrom` of the
    /// way to white, reached at `colourTo`.
    static let highlightColour = 0.464
    static let colourFrom: Float = 0.55
    static let colourTo: Float = 0.86
}

extension PictureControl {
    struct Look {
        /// Steepness of the curve around mid grey, 1 for Standard's.
        var contrast: Double = 1
        /// Colourfulness, 1 for Standard's.
        var saturation: Double = 1
        /// For a monochrome control: how much of red, green and blue makes grey.
        var grey: Vec3?
    }

    var look: Look {
        switch self {
        case .standard: return Look()
        case .neutral: return Look(contrast: 0.93, saturation: 0.87)
        case .vivid: return Look(contrast: 1.10, saturation: 1.39)
        case .portrait: return Look(contrast: 0.97, saturation: 0.95)
        case .landscape: return Look(contrast: 1.07, saturation: 1.22)
        case .monochrome: return Look(grey: Vec3(0.25, 0.65, 0.10))
        case .monochromeYellow: return Look(grey: Vec3(0.38, 0.60, 0.02))
        case .monochromeOrange: return Look(grey: Vec3(0.55, 0.44, 0.01))
        case .monochromeRed: return Look(grey: Vec3(0.80, 0.20, 0.00))
        case .monochromeGreen: return Look(grey: Vec3(0.12, 0.80, 0.08))
        }
    }

    /// The picture this control makes of a scene.
    ///
    /// - Parameter scene: linear light in Rec.709 primaries, mid grey at 0.18, as
    ///   `RawDevelop` gives it.
    /// - Returns: display-ready R′G′B′ in 0…1.
    public func render(_ scene: Vec3) -> Vec3 {
        let look = self.look
        let white = Double(RawDevelop.sceneWhite)
        let r = Double(scene.x) / white, g = Double(scene.y) / white, b = Double(scene.z) / white
        func contrast(_ v: Double) -> Float {
            look.contrast == 1 ? Float(v) : ReferencePipeline.sCurve(Float(v), Float(look.contrast))
        }
        if let grey = look.grey {
            let y = Double(grey.x) * r + Double(grey.y) * g + Double(grey.z) * b
            return Vec3(repeating: contrast(NikonTone.curve(y)))
        }
        let m = NikonTone.mix
        let c = Vec3(
            contrast(NikonTone.curve(m[0, 0] * r + m[0, 1] * g + m[0, 2] * b)),
            contrast(NikonTone.curve(m[1, 0] * r + m[1, 1] * g + m[1, 2] * b)),
            contrast(NikonTone.curve(m[2, 0] * r + m[2, 1] * g + m[2, 2] * b)))
        let y = dot3(c, lumaWeights)
        let t = min(max((y - NikonTone.colourFrom) / (NikonTone.colourTo - NikonTone.colourFrom), 0), 1)
        let spread = NikonTone.saturation * look.saturation * (1 + NikonTone.highlightColour * Double(t * t * (3 - 2 * t)))
        return saturate3(Vec3(repeating: y) + (c - Vec3(repeating: y)) * Float(spread))
    }

    /// Lattice points per axis of `conversionLUT`.
    public static let conversionLUTSize = 65

    /// The control as the conversion of a raw file: `LogCurves.shaper` values in, the
    /// picture out.
    public func conversionLUT() -> CubeLUT {
        CubeLUT.generate(size: PictureControl.conversionLUTSize, title: "\(displayName) (Nikon D300 RAW)") { v in
            render(LogCurves.shaperDecode(v))
        }
    }

    /// Name of the look in the LUT library and in the `.cube` file.
    public var lutName: String {
        "Nikon D300 \(displayName)"
    }

    /// The controls that are put in the LUT library as looks.
    public static let libraryLooks: [PictureControl] = [.standard, .neutral, .vivid, .portrait, .landscape, .monochrome]

    /// The control as a look for a picture that is already a normal picture: a JPEG, or
    /// footage after its conversion.
    ///
    /// The picture is first taken back to the light of its scene through this app's own
    /// conversion curve, set to the same mid grey and the same white as the camera's.
    /// What the look changes is therefore what the camera does differently: the shape
    /// of its curve and its colour. Black, mid grey and white stay where they are.
    public func cube(size: Int = 33) -> CubeLUT {
        var plain = FilmicCurve()
        plain.white = Double(RawDevelop.sceneWhite)
        plain.midOut = pow(Double(PictureControl.standard.render(Vec3(repeating: 0.18)).x), 2.4)
        let tone = plain.uniform
        let power = Double(tone.x), s = Double(tone.y), m = Double(tone.z)
        func scene(_ v: Float) -> Float {
            // The conversion curve, backwards.
            let y = pow(Double(min(max(v, 0), 1)), 2.4)
            return Float(pow(s * y / max(m - y, 1e-9), 1 / power))
        }
        return CubeLUT.generate(size: size, title: lutName) { v in
            render(Vec3(scene(v.x), scene(v.y), scene(v.z)))
        }
    }
}

extension InputSettings {
    /// The LUT a developed raw file is shown through: its Picture Control, and behind
    /// it the conversion LUT the user chose, if any. Nil for every other profile.
    public func rawConversion(chosen: CubeLUT?) -> CubeLUT? {
        guard profile == .nikonRaw else { return nil }
        let control = pictureControl.conversionLUT()
        if conversion == .lut, let chosen {
            return control.followed(by: chosen)
        }
        return control
    }
}

extension CubeLUT {
    /// This LUT with another applied to its result.
    public func followed(by next: CubeLUT) -> CubeLUT {
        var out = self
        var i = 0
        while i < out.data.count {
            let v = next.sample(saturate3(Vec3(data[i], data[i + 1], data[i + 2])))
            out.data[i] = v.x
            out.data[i + 1] = v.y
            out.data[i + 2] = v.z
            i += 3
        }
        return out
    }
}
