import SwiftUI

/// A fine, still grain for the interface's flat surfaces, so the large dark panels and
/// the white controls read as a material rather than as flat fills. It is neutral grey,
/// drawn once into a small tile and repeated, and never moves, so it costs nothing while
/// the app is in use. It is never drawn over the picture or the surround next to it.
enum Grain {
    enum Tone {
        /// Lighter specks, for dark surfaces.
        case onDark
        /// Darker specks, for the white controls.
        case onLight
    }

    /// `defaults write com.evs.color grain -bool NO` turns the grain off, which is how its
    /// cost is measured: the same drag timed with and without it.
    static let isOn = UserDefaults.standard.object(forKey: "grain") as? Bool ?? true

    private static let side = 256
    private static let lightSpecks = tile(white: true, mean: 0.016, deviation: 0.010, seed: 0x9E37_79B9_7F4A_7C15)
    private static let darkSpecks = tile(white: false, mean: 0.024, deviation: 0.014, seed: 0xD1B5_4A32_D192_ED03)

    static func image(for tone: Tone) -> CGImage? {
        guard isOn else { return nil }
        return tone == .onDark ? lightSpecks : darkSpecks
    }

    /// One tile of specks: white or black, each with its own small opacity drawn from a
    /// bell curve. The numbers come from a fixed seed, so the grain is the same on every
    /// launch.
    private static func tile(white: Bool, mean: Double, deviation: Double, seed: UInt64) -> CGImage? {
        var state = seed
        func uniform() -> Double {
            // SplitMix64.
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for index in 0..<(side * side) {
            let normal = (-2 * log(max(uniform(), 1e-12))).squareRoot() * cos(2 * Double.pi * uniform())
            let opacity = min(max(mean + deviation * normal, 0), mean * 3)
            let alpha = UInt8((opacity * 255).rounded())
            // Premultiplied: a white speck's colour equals its alpha, a black one's is zero.
            let colour = white ? alpha : 0
            pixels[index * 4] = colour
            pixels[index * 4 + 1] = colour
            pixels[index * 4 + 2] = colour
            pixels[index * 4 + 3] = alpha
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// The grain itself, filling whatever it is given. One tile pixel is one screen pixel.
struct GrainLayer: View {
    var tone = Grain.Tone.onDark
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let image = Grain.image(for: tone) {
            Image(decorative: image, scale: displayScale)
                .resizable(resizingMode: .tile)
                .interpolation(.none)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// The fill of a panel: the background colour with grain over it.
    func panelBackground() -> some View {
        background(GrainLayer())
            .background(Theme.Palette.background)
    }
}
