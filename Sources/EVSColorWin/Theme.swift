/// Colours, type and measures of the interface: the same values as the Mac app's
/// `Theme`, so the two look alike.
enum Theme {
    /// Behind the picture.
    static let canvas: Paint = 0x0B0B0BFF
    static let background: Paint = 0x101010FF
    static let raised: Paint = 0x1C1C1CFF
    static let surface: Paint = 0x2E2E2EFF
    static let surfaceRaised: Paint = 0x3E3E3EFF
    static let surfaceBright: Paint = 0x505050FF
    static let surfacePressed: Paint = 0x666666FF

    static let textPrimary: Paint = 0xF2F2F2FF
    static let textSecondary: Paint = 0xD2D2D2FF
    static let textTertiary: Paint = 0xB6B6B6FF
    static let textQuiet: Paint = 0x9A9A9AFF
    static let textDisabled: Paint = 0x626262FF

    static let hairline: Paint = 0x303030FF
    static let ring: Paint = 0xFFFFFF1A
    static let ringStrong: Paint = 0xFFFFFF29
    static let hover: Paint = 0xFFFFFF1A
    static let pressed: Paint = 0xFFFFFF29

    static let active: Paint = 0xF5F5F5FF
    static let activeHover: Paint = 0xDADADAFF
    static let activePressed: Paint = 0xC0C0C0FF
    static let onActive: Paint = 0x000000FF
    static let negative: Paint = 0xDE5B5DFF
    static let scrim: Paint = 0x00000099

    /// Spacing in steps of four points.
    static let x1: Float = 4
    static let x2: Float = 8
    static let x3: Float = 12
    static let x4: Float = 16
    static let x6: Float = 24

    static let radiusInner: Float = 4
    static let radiusControl: Float = 6
    static let radiusSurface: Float = 8

    static let row: Float = 24
    static let control: Float = 28
    static let bar: Float = 44
    static let inspectorWidth: Float = 340
    static let rowLabel: Float = 84
    static let rowValue: Float = 40

    /// Weights of type.
    static let regular = 400
    static let medium = 500
    static let semibold = 600
    static let bold = 700
}
