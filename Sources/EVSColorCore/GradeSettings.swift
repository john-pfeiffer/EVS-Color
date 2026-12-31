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

/// Nikon's Picture Controls: how the camera turns what the sensor recorded into a
/// picture. A raw file only notes which one was chosen; the app applies it.
///
/// Standard, Neutral, Vivid and Monochrome are in every D300. Portrait and Landscape
/// were Nikon's free additions for it.
public enum PictureControl: String, Codable, CaseIterable, Identifiable {
    case standard
    case neutral
    case vivid
    case portrait
    case landscape
    case monochrome
    /// Monochrome through a coloured filter, as on black-and-white film: each darkens
    /// the sky more than the one before. Green is for skin.
    case monochromeYellow
    case monochromeOrange
    case monochromeRed
    case monochromeGreen

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .neutral: return "Neutral"
        case .vivid: return "Vivid"
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        case .monochrome: return "Monochrome"
        case .monochromeYellow: return "Monochrome, yellow filter"
        case .monochromeOrange: return "Monochrome, orange filter"
        case .monochromeRed: return "Monochrome, red filter"
        case .monochromeGreen: return "Monochrome, green filter"
        }
    }

    public var isMonochrome: Bool {
        switch self {
        case .standard, .neutral, .vivid, .portrait, .landscape: return false
        case .monochrome, .monochromeYellow, .monochromeOrange, .monochromeRed, .monochromeGreen: return true
        }
    }
}

public struct InputSettings: Codable, Equatable {
    public var profile: InputProfile = .standard
    public var gamut: InputGamut = .auto
    public var conversion: ConversionMode = .builtIn
    /// Name of the conversion LUT in the LUT library.
    public var conversionLUT: String?
    /// For a Nikon raw file: the look the built-in conversion gives it.
    public var pictureControl: PictureControl = .standard

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InputSettings()
        profile = c.value(.profile, d.profile)
        gamut = c.value(.gamut, d.gamut)
        conversion = c.value(.conversion, d.conversion)
        conversionLUT = c.value(.conversionLUT, d.conversionLUT)
        pictureControl = c.value(.pictureControl, d.pictureControl)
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

/// What every effect has in common.
///
/// An effect whose amount is 0 does nothing, so it counts as off, which is how a fresh
/// grade starts out. Switching an effect off by hand leaves its settings as they are.
public protocol EffectSettings: Codable, Equatable {
    var enabled: Bool { get set }
    var amount: Double { get set }
    init()
    /// How the effect looks when it is first switched on.
    static var starting: Self { get }
    /// True when the settings, with the switch on, change the picture.
    var hasEffect: Bool { get }
    /// Gives settings that do nothing something to do.
    mutating func begin()
}

extension EffectSettings {
    init(amount: Double) {
        self.init()
        self.amount = amount
    }

    public var hasEffect: Bool { amount != 0 }

    public mutating func begin() {
        amount = Self.starting.amount
    }

    /// True when the effect changes the picture.
    public var isOn: Bool { enabled && hasEffect }

    /// Switches the effect on or off, with something to see if its amount was nothing.
    public mutating func setOn(_ on: Bool) {
        if on, !hasEffect {
            begin()
        }
        enabled = on
    }
}

public enum BlurStyle: String, Codable, CaseIterable, Identifiable {
    /// Streaks towards and away from a point, like zooming the lens during the exposure.
    case zoom
    /// Streaks around a point.
    case spin
    /// Streaks along a line, like panning past the subject.
    case directional

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zoom: return "Zoom"
        case .spin: return "Spin"
        case .directional: return "Directional"
        }
    }

    /// Zoom and spin turn around a point in the picture.
    public var hasCenter: Bool { self != .directional }
}

/// Movement smeared over the exposure.
public struct BlurSettings: EffectSettings {
    public var enabled = true
    public var style = BlurStyle.zoom
    /// 0…100: how far the picture moves during the exposure.
    public var amount: Double = 0
    /// Degrees, −90…90, for the directional blur: 0 is level, positive rises to the right.
    public var angle: Double = 0
    /// The still point of the zoom and spin blurs, (0, 0) top-left to (1, 1) bottom-right.
    public var centerX: Double = 0.5
    public var centerY: Double = 0.5

    public init() {}

    public static let starting = BlurSettings(amount: 35)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BlurSettings()
        enabled = c.value(.enabled, d.enabled)
        style = c.value(.style, d.style)
        amount = c.value(.amount, d.amount)
        angle = c.value(.angle, d.angle)
        centerX = c.value(.centerX, d.centerX)
        centerY = c.value(.centerY, d.centerY)
    }

    /// How far the picture moves in all: the logarithm of the zoom, the angle of the spin
    /// in radians, or a distance in picture heights.
    public var travel: Double {
        let a = pow(min(max(amount / 100, 0), 1), 1.5)
        switch style {
        case .zoom: return a * 0.55
        case .spin: return a * 0.6
        case .directional: return a * 0.4
        }
    }
}

/// Earlier frames of the clip, seen through the current one.
public struct EchoSettings: EffectSettings {
    public static let maxCopies = 6

    public var enabled = true
    /// 0…100: how strongly the earlier frames show.
    public var amount: Double = 0
    /// 0…100: the time between one copy and the next.
    public var spacing: Double = 35
    public var copies: Double = 4

    public init() {}

    public static let starting = EchoSettings(amount: 60)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EchoSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        spacing = c.value(.spacing, d.spacing)
        copies = c.value(.copies, d.copies)
    }

    public var copyCount: Int { min(max(Int(copies.rounded()), 1), EchoSettings.maxCopies) }

    /// Seconds from one copy to the next.
    public var interval: Double { 0.03 + min(max(spacing / 100, 0), 1) * 0.22 }

    /// Weight of each copy against a current frame of weight 1, newest first. Together
    /// they come to 1.4 at most, so the current frame always shows clearest.
    public var weights: [Double] {
        let a = min(max(amount / 100, 0), 1)
        let fading = (0..<copyCount).map { pow(0.6 + 0.25 * a, Double($0)) }
        let total = fading.reduce(0, +)
        return fading.map { $0 / total * 1.4 * a }
    }
}

/// Light scattered over the whole picture, as a diffusion filter on the lens does.
public struct HazeSettings: EffectSettings {
    public var enabled = true
    /// 0…100: how much of the light is scattered.
    public var amount: Double = 0
    /// 0…100: how far it goes.
    public var size: Double = 60

    public init() {}

    public static let starting = HazeSettings(amount: 40)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HazeSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
    }
}

public enum ColorSplitStyle: String, Codable, CaseIterable, Identifiable {
    /// The colours part more the further they are from the centre, as in a lens.
    case lens
    /// The colours part sideways by the same amount everywhere.
    case sideways

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lens: return "From the centre"
        case .sideways: return "Sideways"
        }
    }
}

public struct ColorSplitSettings: EffectSettings {
    public var enabled = true
    public var style = ColorSplitStyle.lens
    /// 0…100: how far red and blue end up from each other.
    public var amount: Double = 0

    public init() {}

    public static let starting = ColorSplitSettings(amount: 35)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ColorSplitSettings()
        enabled = c.value(.enabled, d.enabled)
        style = c.value(.style, d.style)
        amount = c.value(.amount, d.amount)
    }
}

/// The noise of a camera sensor pushed to a high ISO.
public struct NoiseSettings: EffectSettings {
    public var enabled = true
    public var amount: Double = 0
    public var size: Double = 25
    /// 0…100: 0 is noise in brightness only.
    public var color: Double = 50

    public init() {}

    public static let starting = NoiseSettings(amount: 35)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NoiseSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
        color = c.value(.color, d.color)
    }
}

public enum ShakeStyle: String, Codable, CaseIterable, Identifiable {
    /// The unrest of a camera held in the hand.
    case handheld
    /// Knocks that throw the camera about, with calm in between.
    case hits

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .handheld: return "Handheld"
        case .hits: return "Hits"
        }
    }
}

/// Moves the picture as if the camera had moved. Video only.
public struct ShakeSettings: EffectSettings {
    public var enabled = true
    public var style = ShakeStyle.handheld
    /// 0…100.
    public var amount: Double = 0
    public var speed: Double = 50

    public init() {}

    public static let starting = ShakeSettings(amount: 40)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShakeSettings()
        enabled = c.value(.enabled, d.enabled)
        style = c.value(.style, d.style)
        amount = c.value(.amount, d.amount)
        speed = c.value(.speed, d.speed)
    }
}

public enum GlitchStyle: String, Codable, CaseIterable, Identifiable {
    /// A damaged digital video: blocks from the wrong place, colours left behind.
    case digital
    /// A worn video tape: smeared colour, lines that do not line up, dropouts.
    case tape

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .digital: return "Digital"
        case .tape: return "Tape"
        }
    }
}

public struct GlitchSettings: EffectSettings {
    public var enabled = true
    public var style = GlitchStyle.digital
    /// 0…100.
    public var amount: Double = 0
    /// 0…100: how often it breaks up.
    public var frequency: Double = 50
    /// 0…100: how coarse the damage is, from fine blocks and thin lines to big ones.
    public var size: Double = 50
    /// 1…20: another run of accidents.
    public var variation: Double = 1

    public init() {}

    public static let starting = GlitchSettings(amount: 50)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GlitchSettings()
        enabled = c.value(.enabled, d.enabled)
        style = c.value(.style, d.style)
        amount = c.value(.amount, d.amount)
        frequency = c.value(.frequency, d.frequency)
        size = c.value(.size, d.size)
        variation = c.value(.variation, d.variation)
    }
}

/// The marks of a film that has been through the projector too often.
public struct FilmSettings: EffectSettings {
    public var enabled = true
    /// 0…100.
    public var dust: Double = 0
    public var flicker: Double = 0
    public var wobble: Double = 0
    /// 0…100: how large the dust and hairs are, and how wide the scratches.
    public var size: Double = 50
    /// 1…20: another piece of film.
    public var variation: Double = 1

    /// Dust stands for the whole where one figure is asked for.
    public var amount: Double {
        get { dust }
        set { dust = newValue }
    }

    public var hasEffect: Bool { dust != 0 || flicker != 0 || wobble != 0 }

    public mutating func begin() {
        dust = FilmSettings.starting.dust
        flicker = FilmSettings.starting.flicker
        wobble = FilmSettings.starting.wobble
    }

    public init() {}

    public static let starting: FilmSettings = {
        var s = FilmSettings()
        s.dust = 45
        s.flicker = 40
        s.wobble = 40
        return s
    }()

    private enum CodingKeys: String, CodingKey {
        case enabled, dust, flicker, wobble, size, variation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FilmSettings()
        enabled = c.value(.enabled, d.enabled)
        dust = c.value(.dust, d.dust)
        flicker = c.value(.flicker, d.flicker)
        wobble = c.value(.wobble, d.wobble)
        size = c.value(.size, d.size)
        variation = c.value(.variation, d.variation)
    }
}

/// Stray light that reached the film through a gap in the camera.
public struct LeakSettings: EffectSettings {
    public var enabled = true
    /// 0…100.
    public var amount: Double = 0
    public var speed: Double = 50
    /// 0…100: how large the patches of light are.
    public var size: Double = 50
    /// 1…20: another set of leaks.
    public var variation: Double = 1

    public init() {}

    public static let starting = LeakSettings(amount: 50)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LeakSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        speed = c.value(.speed, d.speed)
        size = c.value(.size, d.size)
        variation = c.value(.variation, d.variation)
    }
}

public struct GlowSettings: EffectSettings {
    public var enabled = true
    /// 0…100.
    public var amount: Double = 0
    /// 0…100: how bright a pixel must be before it glows.
    public var threshold: Double = 60
    /// 0…100: how far the glow spreads.
    public var radius: Double = 50

    public init() {}

    public static let starting = GlowSettings(amount: 40)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GlowSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        threshold = c.value(.threshold, d.threshold)
        radius = c.value(.radius, d.radius)
    }
}

public struct BlurVignetteSettings: EffectSettings {
    public var enabled = true
    /// 0…100: blur strength at the edge of the frame.
    public var amount: Double = 0
    /// 0…100: how large the sharp centre is.
    public var size: Double = 50
    /// 0…100: how gradually sharp turns into blurred.
    public var feather: Double = 50

    public init() {}

    public static let starting = BlurVignetteSettings(amount: 50)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BlurVignetteSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
        feather = c.value(.feather, d.feather)
    }
}

public struct VignetteSettings: EffectSettings {
    public var enabled = true
    /// −100…100: positive darkens the edges, negative lightens them.
    public var amount: Double = 0
    public var size: Double = 50
    public var feather: Double = 50

    public init() {}

    public static let starting = VignetteSettings(amount: 30)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VignetteSettings()
        enabled = c.value(.enabled, d.enabled)
        amount = c.value(.amount, d.amount)
        size = c.value(.size, d.size)
        feather = c.value(.feather, d.feather)
    }
}

public struct GrainSettings: EffectSettings {
    public var enabled = true
    public var amount: Double = 0
    public var size: Double = 30

    public init() {}

    public static let starting = GrainSettings(amount: 35)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GrainSettings()
        enabled = c.value(.enabled, d.enabled)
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
    public var mixer = MixerSettings()
    public var wheels = WheelSettings()
    public var look = LookSettings()
    public var speed = SpeedSettings()
    public var blur = BlurSettings()
    public var echo = EchoSettings()
    public var glow = GlowSettings()
    public var haze = HazeSettings()
    public var blurVignette = BlurVignetteSettings()
    public var vignette = VignetteSettings()
    public var colorSplit = ColorSplitSettings()
    public var shake = ShakeSettings()
    public var glitch = GlitchSettings()
    public var film = FilmSettings()
    public var leaks = LeakSettings()
    public var noise = NoiseSettings()
    public var grain = GrainSettings()
    public var masks: [MaskLayer] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.value(.version, GradeSettings.currentVersion)
        input = c.value(.input, InputSettings())
        lens = c.value(.lens, LensSettings())
        basic = c.value(.basic, BasicSettings())
        mixer = c.value(.mixer, MixerSettings())
        wheels = c.value(.wheels, WheelSettings())
        look = c.value(.look, LookSettings())
        speed = c.value(.speed, SpeedSettings())
        blur = c.value(.blur, BlurSettings())
        echo = c.value(.echo, EchoSettings())
        glow = c.value(.glow, GlowSettings())
        haze = c.value(.haze, HazeSettings())
        blurVignette = c.value(.blurVignette, BlurVignetteSettings())
        vignette = c.value(.vignette, VignetteSettings())
        colorSplit = c.value(.colorSplit, ColorSplitSettings())
        shake = c.value(.shake, ShakeSettings())
        glitch = c.value(.glitch, GlitchSettings())
        film = c.value(.film, FilmSettings())
        leaks = c.value(.leaks, LeakSettings())
        noise = c.value(.noise, NoiseSettings())
        grain = c.value(.grain, GrainSettings())
        masks = c.value(.masks, [])
    }

    /// The same grade with the input, lens and speed sections of another — used when
    /// pasting a look onto footage from another camera, where what describes the footage
    /// should stay put.
    /// What "show original" shows for a file that is not yet a picture, a developed raw
    /// file: the picture its Picture Control makes of it, and nothing of the grade. Nil
    /// for every other file, whose original is the file as it is.
    public var original: GradeSettings? {
        guard input.profile == .nikonRaw else { return nil }
        var g = GradeSettings()
        g.input.profile = .nikonRaw
        g.input.pictureControl = input.pictureControl
        return g
    }

    public func keepingInput(of other: GradeSettings) -> GradeSettings {
        var g = self
        g.input = other.input
        g.lens = other.lens
        g.speed = other.speed
        return g
    }
}
