import Foundation

// The grade model. Everything here is plain data: it is what gets saved per clip,
// stored in presets, copied and pasted, and pushed through undo.
//
// Every struct decodes leniently (missing keys fall back to defaults) so grades
// saved by an older version keep loading after new controls are added.

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

public enum InputGamut: String, Codable, CaseIterable, Identifiable {
    /// Use the profile's native gamut (F-Gamut for F-Log) or the file's colour tag.
    case auto
    case rec709
    case rec2020

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .rec709: return "Rec.709"
        case .rec2020: return "Rec.2020 / F-Gamut"
        }
    }
}

public enum ConversionMode: String, Codable, CaseIterable, Identifiable {
    /// The app's own log → Rec.709 transform.
    case builtIn
    /// A technical LUT supplied by the user (e.g. the camera maker's log → Rec.709 LUT).
    case lut

    public var id: String { rawValue }
}

public struct InputSettings: Codable, Equatable {
    public var profile: InputProfile = .standard
    public var gamut: InputGamut = .auto
    public var conversion: ConversionMode = .builtIn
    /// Name of the conversion LUT in the LUT library.
    public var conversionLUT: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InputSettings()
        profile = c.value(.profile, d.profile)
        gamut = c.value(.gamut, d.gamut)
        conversion = c.value(.conversion, d.conversion)
        conversionLUT = c.value(.conversionLUT, d.conversionLUT)
    }
}

/// The wide-angle picture to straighten: how the camera laid its lens over the frame.
public enum LensMode: String, Codable, CaseIterable, Identifiable {
    /// The picture is shown as it was shot.
    case off
    /// GoPro Wide: the lens's own picture, with the bend of a fisheye.
    case wide
    /// GoPro SuperView: a 4:3 Wide picture, stretched to fill 16:9.
    case superView
    /// GoPro HyperView: an 8:7 Wide picture, stretched to fill 16:9.
    case hyperView

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .wide: return "GoPro Wide"
        case .superView: return "GoPro SuperView"
        case .hyperView: return "GoPro HyperView"
        }
    }

    /// Where Zoom starts. Straightened as wide as they go, the two stretched pictures
    /// show about 120° across, which an ordinary lens never does; these bring all three
    /// to about 100°.
    public var defaultZoom: Double {
        switch self {
        case .off, .wide: return 0
        case .superView: return 40
        case .hyperView: return 50
        }
    }
}

/// Straightening of wide-angle footage. Like the input settings it describes how the file
/// was shot, not how it should look, so it stays with the file.
public struct LensSettings: Codable, Equatable {
    public var mode: LensMode = .off
    /// 0…100: how much of the bend is taken out.
    public var amount: Double = 100
    /// 0…100: 0 is the widest picture without empty edges, 100 is that at twice the size.
    public var zoom: Double = 0

    public init() {}

    /// The usual settings for a lens.
    public init(mode: LensMode) {
        self.mode = mode
        zoom = mode.defaultZoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LensSettings(mode: c.value(.mode, .off))
        mode = d.mode
        amount = c.value(.amount, d.amount)
        zoom = c.value(.zoom, d.zoom)
    }
}

public struct BasicSettings: Codable, Equatable {
    /// Stops, −5…+5. Applied in linear light before the conversion.
    public var exposure: Double = 0
    /// −100…100, positive is warmer.
    public var temperature: Double = 0
    /// −100…100, positive is more magenta.
    public var tint: Double = 0
    public var contrast: Double = 0
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var whites: Double = 0
    public var blacks: Double = 0
    public var saturation: Double = 0
    public var vibrance: Double = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BasicSettings()
        exposure = c.value(.exposure, d.exposure)
        temperature = c.value(.temperature, d.temperature)
        tint = c.value(.tint, d.tint)
        contrast = c.value(.contrast, d.contrast)
        highlights = c.value(.highlights, d.highlights)
        shadows = c.value(.shadows, d.shadows)
        whites = c.value(.whites, d.whites)
        blacks = c.value(.blacks, d.blacks)
        saturation = c.value(.saturation, d.saturation)
        vibrance = c.value(.vibrance, d.vibrance)
    }
}

/// One colour wheel: a point on the unit disc (angle = hue, radius = strength) plus a
/// brightness level. Red sits at 0°, green at 120°, blue at 240°, counter-clockwise.
public struct ColorWheel: Codable, Equatable {
    public var x: Double = 0
    public var y: Double = 0
    /// −100…100.
    public var level: Double = 0

    public init() {}

    public init(x: Double, y: Double, level: Double = 0) {
        self.x = x
        self.y = y
        self.level = level
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = c.value(.x, 0)
        y = c.value(.y, 0)
        level = c.value(.level, 0)
    }

    public var isNeutral: Bool { x == 0 && y == 0 && level == 0 }
}

public struct WheelSettings: Codable, Equatable {
    public var shadows = ColorWheel()
    public var midtones = ColorWheel()
    public var highlights = ColorWheel()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shadows = c.value(.shadows, ColorWheel())
        midtones = c.value(.midtones, ColorWheel())
        highlights = c.value(.highlights, ColorWheel())
    }
}

public struct LookSettings: Codable, Equatable {
    /// Name of the creative LUT in the LUT library.
    public var lut: String?
    /// 0…100.
    public var intensity: Double = 100

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lut = c.value(.lut, nil)
        intensity = c.value(.intensity, 100)
    }
}

public struct GlowSettings: Codable, Equatable {
    /// 0…100; 0 switches the effect (and its render passes) off.
    public var amount: Double = 0
    /// 0…100: how bright a pixel must be before it glows.
    public var threshold: Double = 60
    /// 0…100: how far the glow spreads.
    public var radius: Double = 50

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GlowSettings()
        amount = c.value(.amount, d.amount)
        threshold = c.value(.threshold, d.threshold)
        radius = c.value(.radius, d.radius)
    }
}

public struct BlurVignetteSettings: Codable, Equatable {
    /// 0…100: blur strength at the edge of the frame.
    public var amount: Double = 0
    /// 0…100: how large the sharp centre is.
    public var size: Double = 50
    /// 0…100: how gradually sharp turns into blurred.
    public var feather: Double = 50

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BlurVignetteSettings()
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
        feather = c.value(.feather, d.feather)
    }
}

public struct VignetteSettings: Codable, Equatable {
    /// −100…100: positive darkens the edges, negative lightens them.
    public var amount: Double = 0
    public var size: Double = 50
    public var feather: Double = 50

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VignetteSettings()
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
        feather = c.value(.feather, d.feather)
    }
}

public struct GrainSettings: Codable, Equatable {
    public var amount: Double = 0
    public var size: Double = 30

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GrainSettings()
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
    }
}

public enum MaskShape: String, Codable, CaseIterable, Identifiable {
    /// No shape: the mask covers the whole frame (useful with a luminance range).
    case none
    case radial
    case linear

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Whole frame"
        case .radial: return "Radial"
        case .linear: return "Linear gradient"
        }
    }
}

/// A local adjustment: where it applies (shape and/or luminance range) and what it does.
///
/// Geometry is in normalised image coordinates: (0, 0) is the top-left corner and
/// (1, 1) the bottom-right. Radii and widths are fractions of the image height so a
/// circle stays a circle on any aspect ratio.
public struct MaskLayer: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String = "Mask"
    public var enabled = true

    public var shape: MaskShape = .radial
    public var invert = false
    public var centerX: Double = 0.5
    public var centerY: Double = 0.5
    /// Radial: half-width and half-height. Linear: `radiusX` is the width of the falloff.
    public var radiusX: Double = 0.3
    public var radiusY: Double = 0.3
    /// Degrees, clockwise on screen.
    public var rotation: Double = 0
    /// 0…100.
    public var feather: Double = 50

    public var lumaEnabled = false
    /// 0…100.
    public var lumaLow: Double = 0
    public var lumaHigh: Double = 100
    public var lumaSoftness: Double = 10

    /// 0…100: overall strength of the adjustment.
    public var strength: Double = 100

    public var exposure: Double = 0
    public var contrast: Double = 0
    public var saturation: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0

    public init() {}

    public init(shape: MaskShape, name: String) {
        self.shape = shape
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MaskLayer()
        id = c.value(.id, d.id)
        name = c.value(.name, d.name)
        enabled = c.value(.enabled, d.enabled)
        shape = c.value(.shape, d.shape)
        invert = c.value(.invert, d.invert)
        centerX = c.value(.centerX, d.centerX)
        centerY = c.value(.centerY, d.centerY)
        radiusX = c.value(.radiusX, d.radiusX)
        radiusY = c.value(.radiusY, d.radiusY)
        rotation = c.value(.rotation, d.rotation)
        feather = c.value(.feather, d.feather)
        lumaEnabled = c.value(.lumaEnabled, d.lumaEnabled)
        lumaLow = c.value(.lumaLow, d.lumaLow)
        lumaHigh = c.value(.lumaHigh, d.lumaHigh)
        lumaSoftness = c.value(.lumaSoftness, d.lumaSoftness)
        strength = c.value(.strength, d.strength)
        exposure = c.value(.exposure, d.exposure)
        contrast = c.value(.contrast, d.contrast)
        saturation = c.value(.saturation, d.saturation)
        temperature = c.value(.temperature, d.temperature)
        tint = c.value(.tint, d.tint)
    }

    /// True when the mask would change the picture.
    public var hasEffect: Bool {
        enabled && strength > 0 && (exposure != 0 || contrast != 0 || saturation != 0 || temperature != 0 || tint != 0)
    }
}

public struct GradeSettings: Codable, Equatable {
    public static let currentVersion = 1
    public static let maxMasks = 8

    public var version = GradeSettings.currentVersion
    public var input = InputSettings()
    public var lens = LensSettings()
    public var basic = BasicSettings()
    public var wheels = WheelSettings()
    public var look = LookSettings()
    public var glow = GlowSettings()
    public var blurVignette = BlurVignetteSettings()
    public var vignette = VignetteSettings()
    public var grain = GrainSettings()
    public var masks: [MaskLayer] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.value(.version, GradeSettings.currentVersion)
        input = c.value(.input, InputSettings())
        lens = c.value(.lens, LensSettings())
        basic = c.value(.basic, BasicSettings())
        wheels = c.value(.wheels, WheelSettings())
        look = c.value(.look, LookSettings())
        glow = c.value(.glow, GlowSettings())
        blurVignette = c.value(.blurVignette, BlurVignetteSettings())
        vignette = c.value(.vignette, VignetteSettings())
        grain = c.value(.grain, GrainSettings())
        masks = c.value(.masks, [])
    }

    /// The same grade with the input and lens sections of another — used when pasting a
    /// look onto footage from another camera, where what describes the footage should
    /// stay put.
    public func keepingInput(of other: GradeSettings) -> GradeSettings {
        var g = self
        g.input = other.input
        g.lens = other.lens
        return g
    }
}
