import Foundation

/// A made-up scene to try the app on without camera files: a very bright sun, sky,
/// hills, a colour chart and a grey ramp, so that conversion, highlights, glow and
/// masks all have something to work on.
public struct SampleScene {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// Scene-linear Rec.709 colour at a pixel; 0.18 is mid grey, the sun is far above 1.
    public func color(x: Int, y: Int, sunX: Double) -> Vec3 {
        let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
        let aspect = Double(width) / Double(height)

        // Sky: deep blue overhead, pale and warm at the horizon.
        let horizon = 0.62
        var c: Vec3
        if v < horizon {
            let t = Float(v / horizon)
            let top = Vec3(0.08, 0.2, 0.55), low = Vec3(0.75, 0.62, 0.5)
            c = mix3(top, low, powf(t, 1.6))
        } else {
            // Ground: green falling off into shadow towards the viewer.
            let t = Float((v - horizon) / (1 - horizon))
            c = mix3(Vec3(0.16, 0.2, 0.07), Vec3(0.035, 0.05, 0.03), t)
        }

        // Hills along the horizon.
        let ridge = horizon - 0.07 - 0.05 * sin(u * 9.0) - 0.03 * sin(u * 23.0 + 1.3)
        if v > ridge && v < horizon + 0.02 {
            c = Vec3(0.05, 0.075, 0.06)
        }

        // The sun and its halo.
        let dx = (u - sunX) * aspect, dy = v - 0.2
        let d = (dx * dx + dy * dy).squareRoot()
        if d < 0.045 {
            c = Vec3(14, 12.5, 10)
        } else {
            let halo = Float(exp(-d * 9) * 1.4)
            c += Vec3(1.0, 0.8, 0.55) * halo
        }

        // Colour chart and grey ramp along the bottom.
        if v > 0.8 && v < 0.88 && u > 0.1 && u < 0.9 {
            let patches: [Vec3] = [
                Vec3(0.45, 0.06, 0.05), Vec3(0.5, 0.3, 0.04), Vec3(0.55, 0.5, 0.06), Vec3(0.08, 0.35, 0.09),
                Vec3(0.05, 0.3, 0.45), Vec3(0.05, 0.08, 0.4), Vec3(0.3, 0.07, 0.35), Vec3(0.4, 0.24, 0.18),
            ]
            let index = min(Int((u - 0.1) / 0.8 * Double(patches.count)), patches.count - 1)
            c = patches[index]
        }
        if v > 0.9 && v < 0.97 && u > 0.1 && u < 0.9 {
            let steps = 12.0
            let step = floor((u - 0.1) / 0.8 * steps)
            // From three stops under mid grey to two and a half over.
            c = Vec3(repeating: Float(0.18 * pow(2.0, -3.0 + step * 0.5)))
        }
        return c
    }

    /// The scene as a Nikon D300 would have recorded it in a raw file, with the camera
    /// set to a Picture Control. The picture the app makes of it is `width` by `height`:
    /// the sensor has the rows and columns around it that the camera leaves out.
    public func nikonRaw(pictureControl: PictureControl = .standard, sunX: Double = 0.72) -> Data {
        let camera = NikonCamera.named("NIKON D300")!
        // Seen through a lens, an edge is never as hard as it is drawn: each photosite
        // takes in a little of its neighbours, from a scene twice as fine.
        let fine = SampleScene(width: width * 2, height: height * 2)
        let weights: [Float] = [0.25, 0.5, 0.25]
        var settings = NikonSettings()
        settings.pictureControl = pictureControl
        settings.iso = 200
        settings.whiteBalanceRed = 1.9
        settings.whiteBalanceBlue = 1.3
        let sensor = NikonRawWriter.sensor(
            width: width + camera.left + camera.right, height: height + camera.top + camera.bottom,
            camera: camera, red: 1.9, blue: 1.3
        ) { column, row in
            let x = min(max(column - camera.left, 0), width - 1), y = min(max(row - camera.top, 0), height - 1)
            var sum = Vec3(repeating: 0)
            for dy in 0..<3 {
                for dx in 0..<3 {
                    let fx = min(max(x * 2 + dx - 1, 0), fine.width - 1), fy = min(max(y * 2 + dy - 1, 0), fine.height - 1)
                    sum += fine.color(x: fx, y: fy, sunX: sunX) * (weights[dx] * weights[dy])
                }
            }
            return sum
        }
        return NikonRawWriter.file(sensor: sensor, settings: settings)
    }
}
