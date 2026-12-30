import Foundation

/// The parts of a grade that can be taken from one file to another on their own.
public struct GradeParts: OptionSet, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Light and colour, the colour mixer, the wheels and the look.
    public static let grade = GradeParts(rawValue: 1)
    public static let effects = GradeParts(rawValue: 2)
    public static let masks = GradeParts(rawValue: 4)
    public static let all: GradeParts = [.grade, .effects, .masks]

    /// For a menu item or a message: "Grade", "Effects", "Masks", or "Grade and effects".
    public var name: String {
        if self == .all { return "Everything" }
        var words: [String] = []
        if contains(.grade) { words.append("grade") }
        if contains(.effects) { words.append("effects") }
        if contains(.masks) { words.append("masks") }
        guard let first = words.first else { return "Nothing" }
        words[0] = first.prefix(1).uppercased() + first.dropFirst()
        return words.count > 1 ? words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1] : words[0]
    }
}

extension GradeSettings {
    /// This grade with some parts replaced by another's.
    ///
    /// What describes the file itself is never taken along: how it was recorded, its lens,
    /// and the stretch of it that plays at another speed.
    public func taking(_ parts: GradeParts, from other: GradeSettings) -> GradeSettings {
        var g = self
        if parts.contains(.grade) {
            g.basic = other.basic
            g.mixer = other.mixer
            g.wheels = other.wheels
            g.look = other.look
        }
        if parts.contains(.effects) {
            g.blur = other.blur
            g.echo = other.echo
            g.glow = other.glow
            g.haze = other.haze
            g.blurVignette = other.blurVignette
            g.vignette = other.vignette
            g.colorSplit = other.colorSplit
            g.shake = other.shake
            g.glitch = other.glitch
            g.film = other.film
            g.leaks = other.leaks
            g.noise = other.noise
            g.grain = other.grain
        }
        if parts.contains(.masks) {
            g.masks = other.masks
        }
        return g
    }

    /// True when the part of this grade is as a new file's would be.
    public func isUntouched(_ parts: GradeParts) -> Bool {
        self == taking(parts, from: GradeSettings())
    }
}
