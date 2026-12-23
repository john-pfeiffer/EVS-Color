import Foundation

/// How the camera encoded the picture. Raw values are stable: they are stored in
/// saved grades and passed to the shader as the profile index.
public enum InputProfile: Int, Codable, CaseIterable, Identifiable {
    /// Ordinary display-ready footage and photos (Rec.709 / sRGB).
    case standard = 0
    /// Fujifilm F-Log (X-T4 and most X-series bodies).
    case fLog = 1
    /// Fujifilm F-Log2 (X-H2S and newer).
    case fLog2 = 2
    /// GoPro GP-Log (HERO12 and newer), the LogB curve with base 400.
    case gpLog = 3
    /// GoPro "Flat" colour profile (Protune), the LogB curve with base 113.
    case goProFlat = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard (Rec.709 / sRGB)"
        case .fLog: return "Fujifilm F-Log"
        case .fLog2: return "Fujifilm F-Log2"
        case .gpLog: return "GoPro GP-Log"
        case .goProFlat: return "GoPro Flat"
        }
    }

    public var isLog: Bool { self != .standard }

    /// Multiplier that brings the decoded signal to scene-linear with mid grey at 0.18.
    ///
    /// Fujifilm's curves are already reflectance-referred. GoPro's are sensor-referred
    /// (1.0 = clip) and GoPro does not publish where GP-Log puts mid grey on the HERO12,
    /// so that value is an estimate; the exposure slider absorbs any difference.
    public var sceneScale: Double {
        switch self {
        case .standard, .fLog, .fLog2, .goProFlat: return 1.0
        case .gpLog: return 2.0
        }
    }
}

struct FujiLogParams {
    let a, b, c, d, e, f, cut1, cut2: Float
}

/// Camera transfer functions: `decode` takes a code value to linear light, `encode`
/// goes back. These are the CPU reference; the Metal shader repeats the same math.
public enum LogCurves {
    // Constants from Fujifilm's F-Log and F-Log2 data sheets (Ver.1.0).
    static let fLog = FujiLogParams(
        a: 0.555556, b: 0.009468, c: 0.344676, d: 0.790453,
        e: 8.735631, f: 0.092864, cut1: 0.00089, cut2: 0.100537775223865)
    static let fLog2 = FujiLogParams(
        a: 5.555556, b: 0.064829, c: 0.245281, d: 0.384316,
        e: 8.799461, f: 0.092864, cut1: 0.000889, cut2: 0.100686685370811)

    /// Display gamma used to linearise "standard" footage for exposure and white balance.
    public static let standardGamma: Float = 2.2

    static let ln10: Float = 2.302585092994046

    static func fujiDecode(_ v: Float, _ p: FujiLogParams) -> Float {
        if v >= p.cut2 {
            return (expf((v - p.d) / p.c * ln10) - p.b) / p.a
        }
        return (v - p.f) / p.e
    }

    static func fujiEncode(_ x: Float, _ p: FujiLogParams) -> Float {
        if x >= p.cut1 {
            return p.c * (logf(p.a * x + p.b) / ln10) + p.d
        }
        return p.e * x + p.f
    }

    /// GoPro "LogB": `log(L·(B−1)+1) / log(B)`.
    static func logBDecode(_ v: Float, lnBase: Float, base: Float) -> Float {
        (expf(v * lnBase) - 1) / (base - 1)
    }

    static func logBEncode(_ x: Float, lnBase: Float, base: Float) -> Float {
        logf(max(x, 0) * (base - 1) + 1) / lnBase
    }

    static let ln400: Float = 5.991464547107982
    static let ln113: Float = 4.727387818712341

    public static func decode(_ v: Float, _ profile: InputProfile) -> Float {
        switch profile {
        case .standard:
            return v < 0 ? -powf(-v, standardGamma) : powf(v, standardGamma)
        case .fLog: return fujiDecode(v, fLog)
        case .fLog2: return fujiDecode(v, fLog2)
        case .gpLog: return logBDecode(v, lnBase: ln400, base: 400)
        case .goProFlat: return logBDecode(v, lnBase: ln113, base: 113)
        }
    }

    public static func encode(_ x: Float, _ profile: InputProfile) -> Float {
        switch profile {
        case .standard:
            return x < 0 ? -powf(-x, 1 / standardGamma) : powf(x, 1 / standardGamma)
        case .fLog: return fujiEncode(x, fLog)
        case .fLog2: return fujiEncode(x, fLog2)
        case .gpLog: return logBEncode(x, lnBase: ln400, base: 400)
        case .goProFlat: return logBEncode(x, lnBase: ln113, base: 113)
        }
    }

    public static func decode(_ v: Vec3, _ profile: InputProfile) -> Vec3 {
        Vec3(decode(v.x, profile), decode(v.y, profile), decode(v.z, profile))
    }

    public static func encode(_ v: Vec3, _ profile: InputProfile) -> Vec3 {
        Vec3(encode(v.x, profile), encode(v.y, profile), encode(v.z, profile))
    }
}
