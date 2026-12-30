import Foundation

/// The colours the mixer picks out, in their order around the colour circle.
public enum MixerBand: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .aqua: return "Aqua"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .magenta: return "Magenta"
        }
    }

    /// Where the colour lies on the circle, in degrees: red 0, green 120, blue 240. The
    /// warm colours are closer together, as they are to the eye.
    public var hue: Double {
        switch self {
        case .red: return 0
        case .orange: return 30
        case .yellow: return 60
        case .green: return 120
        case .aqua: return 180
        case .blue: return 240
        case .purple: return 270
        case .magenta: return 300
        }
    }

    var index: Int { MixerBand.allCases.firstIndex(of: self)! }

    /// The colours on either side.
    public var previous: MixerBand {
        MixerBand.allCases[(index + MixerBand.allCases.count - 1) % MixerBand.allCases.count]
    }

    public var next: MixerBand {
        MixerBand.allCases[(index + 1) % MixerBand.allCases.count]
    }
}

/// What the mixer does to one colour. Every value runs from −100 to 100.
public struct MixerAdjustment: Codable, Equatable {
    /// Moves the colour around the circle: −100 makes it the colour before it, 100 the
    /// one after.
    public var hue: Double = 0
    /// −100 leaves grey, 100 is twice as strong.
    public var saturation: Double = 0
    public var brightness: Double = 0

    public init() {}

    public init(hue: Double = 0, saturation: Double = 0, brightness: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = c.value(.hue, 0)
        saturation = c.value(.saturation, 0)
        brightness = c.value(.brightness, 0)
    }

    public var isNeutral: Bool { hue == 0 && saturation == 0 && brightness == 0 }
}

/// Changes one colour of the picture and leaves the others: the orange of a sunset a
/// little redder, the blue of a sky deeper. A colour between two of the mixer's eight
/// gets a part of what each of them gets.
public struct MixerSettings: Codable, Equatable {
    public var red = MixerAdjustment()
    public var orange = MixerAdjustment()
    public var yellow = MixerAdjustment()
    public var green = MixerAdjustment()
    public var aqua = MixerAdjustment()
    public var blue = MixerAdjustment()
    public var purple = MixerAdjustment()
    public var magenta = MixerAdjustment()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        red = c.value(.red, MixerAdjustment())
        orange = c.value(.orange, MixerAdjustment())
        yellow = c.value(.yellow, MixerAdjustment())
        green = c.value(.green, MixerAdjustment())
        aqua = c.value(.aqua, MixerAdjustment())
        blue = c.value(.blue, MixerAdjustment())
        purple = c.value(.purple, MixerAdjustment())
        magenta = c.value(.magenta, MixerAdjustment())
    }

    public subscript(band: MixerBand) -> MixerAdjustment {
        get {
            switch band {
            case .red: return red
            case .orange: return orange
            case .yellow: return yellow
            case .green: return green
            case .aqua: return aqua
            case .blue: return blue
            case .purple: return purple
            case .magenta: return magenta
            }
        }
        set {
            switch band {
            case .red: red = newValue
            case .orange: orange = newValue
            case .yellow: yellow = newValue
            case .green: green = newValue
            case .aqua: aqua = newValue
            case .blue: blue = newValue
            case .purple: purple = newValue
            case .magenta: magenta = newValue
            }
        }
    }

    public var isNeutral: Bool { self == MixerSettings() }
}

/// The colour mixer's arithmetic. `apply` is the CPU twin of `evs_mixer` in the shader.
public enum ColorMixer {
    /// The shader looks the adjustment up in a table with a point every 30° of hue.
    public static let tableSize = 12

    /// The furthest Brightness goes, in stops, down and up. Up is less, because a strong
    /// colour has little room above it.
    static let darkest = 1.5, lightest = 1.0

    /// What happens at each point of the table — x: how far the hue moves, in sixths of the
    /// circle, y: saturation, as a factor, z: brightness in stops.
    ///
    /// The eight colours are not evenly spaced, but each lies on a point of the table, and
    /// a point between two colours is halfway between what they get. So the table, read
    /// with straight lines between its points, is the adjustment for every hue.
    public static func table(_ s: MixerSettings) -> [Vec4] {
        func node(_ band: MixerBand) -> (Double, Double, Double) {
            let a = s[band]
            let hue = min(max(a.hue / 100, -1), 1)
            // To the neighbour on that side, however far away it is.
            var gap = hue > 0 ? band.next.hue - band.hue : band.hue - band.previous.hue
            if gap < 0 { gap += 360 }
            let brightness = min(max(a.brightness / 100, -1), 1)
            return (
                hue * gap / 60,
                1 + min(max(a.saturation / 100, -1), 1),
                brightness * (brightness < 0 ? darkest : lightest))
        }
        var points = [(Double, Double, Double)?](repeating: nil, count: tableSize)
        for band in MixerBand.allCases {
            points[Int(band.hue / 30)] = node(band)
        }
        return (0..<tableSize).map { i in
            if let p = points[i] {
                return Vec4(Float(p.0), Float(p.1), Float(p.2), 0)
            }
            // Never two empty points in a row.
            let a = points[(i + tableSize - 1) % tableSize]!, b = points[(i + 1) % tableSize]!
            return Vec4(Float((a.0 + b.0) / 2), Float((a.1 + b.1) / 2), Float((a.2 + b.2) / 2), 0)
        }
    }

    /// Hue in sixths of the circle, 0..<6: 0 red, 1 yellow, 2 green, 3 aqua, 4 blue, 5 magenta.
    static func hue(_ c: Vec3, _ mx: Float, _ chroma: Float) -> Float {
        var h: Float
        if c.x >= mx {
            h = (c.y - c.z) / chroma
        } else if c.y >= mx {
            h = 2 + (c.z - c.x) / chroma
        } else {
            h = 4 + (c.x - c.y) / chroma
        }
        if h < 0 { h += 6 }
        return h
    }

    /// The purest colour of a hue: its largest part 1, its smallest 0.
    static func pure(_ h: Float) -> Vec3 {
        func part(_ offset: Float) -> Float {
            let t = h / 6 + offset
            return saturatef(abs((t - t.rounded(.down)) * 6 - 3) - 1)
        }
        return Vec3(part(0), part(2.0 / 3.0), part(1.0 / 3.0))
    }

    /// Brings a colour back into range by taking colour out of it, which keeps its hue and
    /// its brightness `l`.
    static func fit(_ c: Vec3, _ l: Float) -> Vec3 {
        let mx = max(c.x, max(c.y, c.z)), mn = min(c.x, min(c.y, c.z))
        var t: Float = 1
        if mx > 1 { t = min(t, (1 - l) / (mx - l)) }
        if mn < 0 { t = min(t, l / (l - mn)) }
        return saturate3(Vec3(repeating: l) + (c - Vec3(repeating: l)) * t)
    }

    public static func apply(_ cIn: Vec3, table: [Vec4]) -> Vec3 {
        var c = cIn
        let mx = max(c.x, max(c.y, c.z)), mn = min(c.x, min(c.y, c.z))
        let chroma = mx - mn
        // Grey has no hue to go by.
        if chroma < 1e-4 { return c }
        let h = hue(c, mx, chroma)
        let t = h * 2
        let cell = t.rounded(.down)
        let i = Int(cell) % tableSize
        let m = table[i] + (table[(i + 1) % tableSize] - table[i]) * (t - cell)
        let l = dot3(c, lumaWeights)

        // Hue: turned around the grey axis, and as bright as it was.
        if m.x != 0 {
            let turned = Vec3(repeating: mn) + pure(h + m.x) * chroma
            let lt = dot3(turned, lumaWeights)
            c = fit(turned * (l / max(lt, 1e-4)), l)
        }

        // Saturation.
        c = fit(Vec3(repeating: l) + (c - Vec3(repeating: l)) * m.y, l)

        // Brightness, for as far as the pixel has the colour at all.
        let stops = m.z * smoothstepf(0, 0.3, chroma / (mx + 0.1))
        let gain = powf(2, stops)
        if gain > 1 {
            // Brighter as the colour it is, as far as that goes, and paler from there.
            let top = max(c.x, max(c.y, c.z))
            let fits = min(gain, 1 / max(top, 1e-3))
            c = Vec3(repeating: 1) - (Vec3(repeating: 1) - c * fits) * (fits / gain)
        } else {
            c *= gain
        }
        return saturate3(c)
    }
}
