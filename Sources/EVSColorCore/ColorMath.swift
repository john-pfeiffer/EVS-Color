import Foundation

/// RGB primaries the pipeline knows about.
public enum Primaries: String, Codable, CaseIterable {
    case rec709
    case rec2020

    /// CIE xy chromaticities of R, G, B.
    var xy: [(Double, Double)] {
        switch self {
        case .rec709: return [(0.640, 0.330), (0.300, 0.600), (0.150, 0.060)]
        case .rec2020: return [(0.708, 0.292), (0.170, 0.797), (0.131, 0.046)]
        }
    }
}

public enum ColorMath {
    /// D65 white point.
    public static let d65 = (x: 0.3127, y: 0.3290)

    static func xyToXYZ(_ x: Double, _ y: Double) -> [Double] {
        [x / y, 1.0, (1.0 - x - y) / y]
    }

    /// Linear RGB → CIE XYZ for the given primaries with a D65 white.
    public static func rgbToXYZ(_ p: Primaries) -> Mat3 {
        let c = p.xy.map { xyToXYZ($0.0, $0.1) }
        let prim = Mat3([
            c[0][0], c[1][0], c[2][0],
            c[0][1], c[1][1], c[2][1],
            c[0][2], c[1][2], c[2][2],
        ])
        let white = xyToXYZ(d65.x, d65.y)
        let s = prim.inverse.apply(white)
        return prim * Mat3.diagonal(s[0], s[1], s[2])
    }

    public static func xyzToRGB(_ p: Primaries) -> Mat3 { rgbToXYZ(p).inverse }

    /// Linear RGB in `from` primaries → linear RGB in `to` primaries.
    public static func convert(from: Primaries, to: Primaries) -> Mat3 {
        if from == to { return .identity }
        return xyzToRGB(to) * rgbToXYZ(from)
    }

    static let bradford = Mat3([
        0.8951, 0.2664, -0.1614,
        -0.7502, 1.7135, 0.0367,
        0.0389, -0.0685, 1.0296,
    ])

    /// Bradford chromatic adaptation (XYZ → XYZ) from one white point to another.
    static func adaptation(fromXY src: (Double, Double), toXY dst: (Double, Double)) -> Mat3 {
        let s = bradford.apply(xyToXYZ(src.0, src.1))
        let d = bradford.apply(xyToXYZ(dst.0, dst.1))
        return bradford.inverse * Mat3.diagonal(d[0] / s[0], d[1] / s[1], d[2] / s[2]) * bradford
    }

    /// Planckian locus (Kim et al. approximation), valid from 1667 K to 25000 K.
    static func planckianXY(_ kelvin: Double) -> (Double, Double) {
        let t = min(max(kelvin, 1667), 25000)
        let x: Double
        if t <= 4000 {
            x = -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
        } else {
            x = -3.0258469e9 / (t * t * t) + 2.1070379e6 / (t * t) + 0.2226347e3 / t + 0.240390
        }
        let y: Double
        if t <= 2222 {
            y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        } else if t <= 4000 {
            y = -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        return (x, y)
    }

    static func xyToUV(_ x: Double, _ y: Double) -> (Double, Double) {
        let d = -2 * x + 12 * y + 3
        return (4 * x / d, 6 * y / d)
    }

    static func uvToXY(_ u: Double, _ v: Double) -> (Double, Double) {
        let d = 2 * u - 8 * v + 4
        return (3 * u / d, 2 * v / d)
    }

    /// Mireds of shift at temperature = ±100.
    static let temperatureRangeMired = 80.0
    /// Distance from the Planckian locus (CIE 1960 Duv) at tint = ±100.
    static let tintRangeDuv = 0.03

    /// White-balance matrix in linear RGB for the given primaries.
    ///
    /// `temperature` and `tint` run −100…100; positive temperature warms the picture
    /// and positive tint pushes it towards magenta, matching the usual convention.
    /// The matrix is a Bradford adaptation from the light the sliders imply to D65,
    /// scaled so a neutral grey keeps its luminance. (0, 0) is exactly the identity.
    public static func whiteBalance(temperature: Double, tint: Double, primaries: Primaries) -> Mat3 {
        if temperature == 0 && tint == 0 { return .identity }
        let neutralMired = 1e6 / 6504.0
        let srcMired = min(max(neutralMired - temperature / 100.0 * temperatureRangeMired, 40), 600)
        let duv = tint / 100.0 * tintRangeDuv

        func locusUV(_ mired: Double) -> (Double, Double) {
            let xy = planckianXY(1e6 / mired)
            return xyToUV(xy.0, xy.1)
        }
        let base = locusUV(neutralMired)
        let p = locusUV(srcMired)
        // Normal to the locus at the shifted point, pointing towards green (+v).
        let a = locusUV(srcMired - 0.5), b = locusUV(srcMired + 0.5)
        var tx = b.0 - a.0, ty = b.1 - a.1
        let len = (tx * tx + ty * ty).squareRoot()
        tx /= len
        ty /= len
        var nx = -ty, ny = tx
        if ny < 0 {
            nx = -nx
            ny = -ny
        }
        // Offset relative to the neutral point so that zero sliders land exactly on D65.
        let d65uv = xyToUV(d65.x, d65.y)
        let u = d65uv.0 + (p.0 - base.0) + nx * duv
        let v = d65uv.1 + (p.1 - base.1) + ny * duv
        let srcXY = uvToXY(u, v)

        let cat = adaptation(fromXY: srcXY, toXY: (d65.x, d65.y))
        var mtx = xyzToRGB(primaries) * cat * rgbToXYZ(primaries)
        // Keep neutral luminance constant.
        let lumaRow = rgbToXYZ(primaries)
        let grey = mtx.apply([1, 1, 1])
        let y = lumaRow[1, 0] * grey[0] + lumaRow[1, 1] * grey[1] + lumaRow[1, 2] * grey[2]
        mtx = mtx * (1.0 / y)
        return mtx
    }
}

/// Y′CbCr ⇄ R′G′B′ conversion for the pixel formats video decoders hand back.
public enum YCbCr {
    public enum Matrix: String, Codable {
        case bt601, bt709, bt2020

        var kr: Double {
            switch self {
            case .bt601: return 0.299
            case .bt709: return 0.2126
            case .bt2020: return 0.2627
            }
        }

        var kb: Double {
            switch self {
            case .bt601: return 0.114
            case .bt709: return 0.0722
            case .bt2020: return 0.0593
            }
        }
    }

    /// Scale and offset that take a normalised texture sample to nominal Y′ (0…1)
    /// or Cb/Cr (−0.5…0.5): `value = sample * scale + offset`.
    ///
    /// `bitDepth` is the meaningful depth; 10-bit formats store their samples in the
    /// top bits of a 16-bit word, so `containerBits` is 16 there.
    static func sampleMapping(bitDepth: Int, containerBits: Int, fullRange: Bool, chroma: Bool) -> (scale: Double, offset: Double) {
        let containerMax = Double((1 << containerBits) - 1)
        let shift = Double(1 << (containerBits - bitDepth))
        // code = sample * containerMax / shift
        let toCode = containerMax / shift
        let unit = Double(1 << (bitDepth - 8))
        if fullRange {
            let maxCode = Double((1 << bitDepth) - 1)
            if chroma {
                return (toCode / maxCode, -Double(1 << (bitDepth - 1)) / maxCode)
            }
            return (toCode / maxCode, 0)
        }
        if chroma {
            return (toCode / (224 * unit), -(128 * unit) / (224 * unit))
        }
        return (toCode / (219 * unit), -(16 * unit) / (219 * unit))
    }

    /// Three rows `(cy, ccb, ccr, offset)` so that `R′ = dot(row.xyz, sample) + row.w`,
    /// where `sample` is the raw normalised (Y, Cb, Cr) read from the textures.
    public static func toRGBRows(matrix: Matrix, bitDepth: Int, containerBits: Int, fullRange: Bool) -> [Vec4] {
        let kr = matrix.kr, kb = matrix.kb, kg = 1 - kr - kb
        let y = sampleMapping(bitDepth: bitDepth, containerBits: containerBits, fullRange: fullRange, chroma: false)
        let c = sampleMapping(bitDepth: bitDepth, containerBits: containerBits, fullRange: fullRange, chroma: true)
        // Nominal conversion: [R G B] = [Y + a·Cr, Y − b·Cb − c·Cr, Y + d·Cb]
        let nominal: [[Double]] = [
            [1, 0, 2 * (1 - kr)],
            [1, -2 * kb * (1 - kb) / kg, -2 * kr * (1 - kr) / kg],
            [1, 2 * (1 - kb), 0],
        ]
        return nominal.map { n in
            let cy = n[0] * y.scale
            let ccb = n[1] * c.scale
            let ccr = n[2] * c.scale
            let off = n[0] * y.offset + n[1] * c.offset + n[2] * c.offset
            return Vec4(Float(cy), Float(ccb), Float(ccr), Float(off))
        }
    }

    /// Three rows `(cr, cg, cb, offset)` so that `sample = dot(row.xyz, R′G′B′) + row.w`
    /// gives the normalised value to write into the Y, Cb and Cr textures.
    public static func fromRGBRows(matrix: Matrix, bitDepth: Int, containerBits: Int, fullRange: Bool) -> [Vec4] {
        let kr = matrix.kr, kb = matrix.kb, kg = 1 - kr - kb
        let y = sampleMapping(bitDepth: bitDepth, containerBits: containerBits, fullRange: fullRange, chroma: false)
        let c = sampleMapping(bitDepth: bitDepth, containerBits: containerBits, fullRange: fullRange, chroma: true)
        let nominal: [[Double]] = [
            [kr, kg, kb],
            [-kr / (2 * (1 - kb)), -kg / (2 * (1 - kb)), 0.5],
            [0.5, -kg / (2 * (1 - kr)), -kb / (2 * (1 - kr))],
        ]
        var rows: [Vec4] = []
        for (i, n) in nominal.enumerated() {
            let map = i == 0 ? y : c
            // nominal = sample * scale + offset  →  sample = (nominal − offset) / scale
            rows.append(Vec4(Float(n[0] / map.scale), Float(n[1] / map.scale), Float(n[2] / map.scale),
                             Float(-map.offset / map.scale)))
        }
        return rows
    }
}
