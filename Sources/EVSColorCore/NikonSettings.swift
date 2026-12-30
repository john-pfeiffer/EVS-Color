import Foundation

/// Nikon's Active D-Lighting: the camera holds the exposure back and lifts the shadows.
public enum ActiveDLighting: Int, Codable, CaseIterable {
    case off = 0
    case low = 1
    case normal = 3
    case high = 5
    case extraHigh = 7
    case auto = 0xFFFF

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .low: return "Low"
        case .normal: return "Normal"
        case .high: return "High"
        case .extraHigh: return "Extra high"
        case .auto: return "Auto"
        }
    }
}

/// What a Nikon camera noted in a raw file about how it was set.
public struct NikonSettings: Equatable {
    /// The Picture Control the picture was taken with. For one the photographer made,
    /// the control it was made from.
    public var pictureControl: PictureControl?
    /// The control's name as the camera has it: "STANDARD", or a name the photographer gave.
    public var pictureControlName: String?
    /// The sensitivity the camera was set to, where "Lo 1" on a D300 reads 100.
    public var iso: Double?
    public var activeDLighting: ActiveDLighting?
    /// Gain of red and of blue for the white balance as shot, with green at 1.
    public var whiteBalanceRed: Double?
    public var whiteBalanceBlue: Double?

    public init() {}

    /// Reads the settings from a Nikon raw file. Nil when the file is not one.
    public init?(_ data: Data) {
        guard let file = try? NikonFile(data) else { return nil }
        self = file.settings
    }

    /// The notes Nikon keeps in the file are a small TIFF file of their own.
    init(makerNote notes: TIFFDirectory) {
        // White balance: red, blue, green, green.
        if let levels = notes.rationals(0x000C), levels.count >= 2, levels[0] > 0, levels[1] > 0 {
            let green = levels.count >= 3 && levels[2] > 0 ? levels[2] : 1
            whiteBalanceRed = levels[0] / green
            whiteBalanceBlue = levels[1] / green
        }
        if let value = notes.int(0x0022) {
            activeDLighting = ActiveDLighting(rawValue: value)
        }
        // Sensitivity is kept in twelfths of a stop from ISO 3.125.
        if let info = notes.bytes(0x0025), let step = info.first, step > 0 {
            iso = 100 * pow(2, Double(step) / 12 - 5)
        } else if let pair = notes.ints(0x0002), pair.count >= 2, pair[1] > 0 {
            iso = Double(pair[1])
        }
        // Picture Control: a version, the control's name, the name of the one it was made
        // from, then one byte for each adjustment.
        if let raw = notes.bytes(0x0023), raw.count >= 58 {
            let control = Array(raw)
            let name = TIFFDirectory.text(control[4..<24])
            let base = TIFFDirectory.text(control[24..<44])
            pictureControlName = name.isEmpty ? nil : name
            pictureControl = PictureControl(nikonName: base.isEmpty ? name : base, filter: Int(control[55]))
        }
    }
}

extension PictureControl {
    /// The control for the name a Nikon camera writes, and for Monochrome its filter:
    /// 0x80 none, then yellow, orange, red and green.
    init?(nikonName: String, filter: Int = 0x80) {
        switch nikonName.uppercased() {
        case "STANDARD": self = .standard
        case "NEUTRAL": self = .neutral
        case "VIVID": self = .vivid
        case "PORTRAIT": self = .portrait
        case "LANDSCAPE": self = .landscape
        case "MONOCHROME":
            switch filter {
            case 0x81: self = .monochromeYellow
            case 0x82: self = .monochromeOrange
            case 0x83: self = .monochromeRed
            case 0x84: self = .monochromeGreen
            default: self = .monochrome
            }
        // The optional D2X modes and anything newer start from the camera's usual look.
        case let other where !other.isEmpty: self = .standard
        default: return nil
        }
    }

    /// The name and filter byte a Nikon camera writes for this control.
    var nikonName: (name: String, filter: Int) {
        switch self {
        case .standard: return ("STANDARD", 0xFF)
        case .neutral: return ("NEUTRAL", 0xFF)
        case .vivid: return ("VIVID", 0xFF)
        case .portrait: return ("PORTRAIT", 0xFF)
        case .landscape: return ("LANDSCAPE", 0xFF)
        case .monochrome: return ("MONOCHROME", 0x80)
        case .monochromeYellow: return ("MONOCHROME", 0x81)
        case .monochromeOrange: return ("MONOCHROME", 0x82)
        case .monochromeRed: return ("MONOCHROME", 0x83)
        case .monochromeGreen: return ("MONOCHROME", 0x84)
        }
    }
}
