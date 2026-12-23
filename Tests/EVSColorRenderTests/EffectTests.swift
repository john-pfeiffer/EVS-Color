import EVSColorCore
import Metal
import XCTest
@testable import EVSColorRender

/// The effects that work on the whole picture: blurs, echo, haze, colour split and noise.
final class EffectTests: XCTestCase {
    // MARK: Helpers

    /// Light as the shaders count it: display value → linear, highlights opened up.
    private func light(_ c: Vec3) -> Vec3 {
        func lin(_ v: Float) -> Float { pow(min(max(v, 0), 1), 2.2) }
        let l = Vec3(lin(c.x), lin(c.y), lin(c.z))
        return l / (1 - 0.8 * max(l.x, max(l.y, l.z)))
    }

    /// A picture worked out pixel by pixel.
    private func picture(_ w: Int, _ h: Int, _ color: (Int, Int) -> Vec3) -> [Float] {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = color(x, y), i = (y * w + x) * 4
                px[i] = c.x
                px[i + 1] = c.y
                px[i + 2] = c.z
            }
        }
        return px
    }

    /// Soft shapes and hard edges in several colours.
    private func scene(_ w: Int, _ h: Int) -> [Float] {
        picture(w, h) { x, y in
            let u = Float(x) / Float(w), v = Float(y) / Float(h)
            if (x / 12 + y / 9) % 5 == 0 { return Vec3(0.95, 0.9, 0.7) }
            return Vec3(0.2 + 0.5 * u, 0.3 + 0.3 * v, 0.6 - 0.4 * u * v)
        }
    }

    private func render(_ r: Renderer, _ px: [Float], _ w: Int, _ h: Int, time: Double? = nil, view: ViewTransform = .identity,
                        target size: (Int, Int)? = nil, _ configure: (inout GradeSettings) -> Void) throws -> [Float] {
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        var settings = GradeSettings()
        configure(&settings)
        var options = FrameOptions(settings: settings)
        options.ditherAmplitude = 0
        options.time = time
        let target = try r.makeOutputTexture(width: size?.0 ?? w, height: size?.1 ?? h)
        guard let cb = r.commandQueue.makeCommandBuffer() else { throw RendererError.resource("command buffer") }
        try r.encode(commandBuffer: cb, source: FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h),
                     options: options, view: view, target: target)
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        return Renderer.readPixels(target)
    }

    private func worst(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $1.0.isNaN || $1.1.isNaN ? .infinity : max($0, abs($1.0 - $1.1)) }
    }

    /// Every new effect, each on its own.
    private let each: [(name: String, set: (inout GradeSettings) -> Void)] = [
        ("zoom", { $0.blur.amount = 40 }),
        ("spin", { $0.blur.amount = 40; $0.blur.style = .spin }),
        ("directional", { $0.blur.amount = 40; $0.blur.style = .directional; $0.blur.angle = 30 }),
        ("haze", { $0.haze.amount = 50 }),
        ("split", { $0.colorSplit.amount = 60 }),
        ("sideways split", { $0.colorSplit.amount = 60; $0.colorSplit.style = .sideways }),
        ("noise", { $0.noise.amount = 60 }),
    ]

    // MARK: Switching off

    func testSwitchedOffEffectsChangeNothing() throws {
        let r = try makeRenderer()
        let w = 160, h = 90, px = scene(w, h)
        let plain = try render(r, px, w, h, time: 1) { _ in }
        let off = try render(r, px, w, h, time: 1) {
            $0.blur.amount = 80
            $0.blur.enabled = false
            $0.echo.amount = 80
            $0.echo.enabled = false
            $0.haze.amount = 80
            $0.haze.enabled = false
            $0.colorSplit.amount = 80
            $0.colorSplit.enabled = false
            $0.noise.amount = 80
            $0.noise.enabled = false
            $0.glow.amount = 80
            $0.glow.enabled = false
            $0.blurVignette.amount = 80
            $0.blurVignette.enabled = false
            $0.vignette.amount = 80
            $0.vignette.enabled = false
            $0.grain.amount = 80
            $0.grain.enabled = false
        }
        XCTAssertEqual(plain, off)
        for (name, set) in each {
            XCTAssertGreaterThan(worst(plain, try render(r, px, w, h, time: 1, set)), 0.02, "\(name) does something")
        }
        // And nothing lingers once they are off again.
        XCTAssertEqual(plain, try render(r, px, w, h, time: 1) { _ in })
    }

    /// Going by way of a prepared picture must not soften or shift anything, wherever the
    /// viewer puts it.
    func testPreparedPictureIsExact() throws {
        let r = try makeRenderer()
        let w = 160, h = 90, px = scene(w, h)
        for (view, size) in [(ViewTransform.identity, (160, 90)),
                             (ViewTransform(scale: 1, originX: 7.5, originY: 3.25), (180, 100)),
                             (ViewTransform(scale: 0.63, originX: 10.4, originY: -6.7), (130, 50)),
                             (ViewTransform(scale: 3, originX: -60, originY: -30), (200, 120))] {
            var plain = try render(r, px, w, h, view: view, target: size) { _ in }
            var prepared = try render(r, px, w, h, view: view, target: size) {
                $0.blur.style = .directional
                $0.blur.amount = 0.0001
            }
            if view.scale > 1 {
                // Zoomed in, the pixels in between are blended as light, so compare the
                // ones in the middle of each picture pixel.
                func centres(_ image: [Float]) -> [Float] {
                    var kept: [Float] = []
                    for y in stride(from: 1, to: size.1, by: 3) {
                        for x in stride(from: 1, to: size.0, by: 3) {
                            let c = pixel(image, size.0, x, y)
                            kept += [c.x, c.y, c.z]
                        }
                    }
                    return kept
                }
                plain = centres(plain)
                prepared = centres(prepared)
            }
            XCTAssertLessThan(worst(plain, prepared), 0.004, "\(view)")
        }
    }

    func testMaskOverlayShowsOverTheBlur() throws {
        let r = try makeRenderer()
        let w = 96, h = 64
        var mask = MaskLayer(shape: .radial, name: "m")
        mask.radiusX = 0.2
        mask.radiusY = 0.2
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: solidPixels(width: w, height: h, Vec3(repeating: 0.4)))
        var options = FrameOptions(settings: GradeSettings())
        options.settings.masks = [mask]
        options.settings.blur.amount = 60
        options.overlayMask = mask.id
        let out = Renderer.readPixels(try r.renderImage(
            source: FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h), options: options))
        let inside = pixel(out, w, w / 2, h / 2)
        XCTAssertGreaterThan(inside.x - inside.y, 0.2, "mask area is tinted red")
        assertColor(pixel(out, w, 2, 2), Vec3(repeating: 0.4), accuracy: 0.004, "outside the mask")
    }

    // MARK: Blur

    func testFlatPictureStaysFlat() throws {
        let r = try makeRenderer()
        let w = 160, h = 90, color = Vec3(0.8, 0.5, 0.2)
        let px = solidPixels(width: w, height: h, color)
        for (name, set) in each where name != "noise" {
            let out = try render(r, px, w, h, set)
            // The corners too: nothing dark may come in from outside the picture.
            for (x, y) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w / 2, h / 2), (w / 2, 0), (3, h / 2)] {
                assertColor(pixel(out, w, x, y), color, accuracy: 0.006, "\(name) at \(x),\(y)")
            }
        }
    }

    /// A single bright point turns into one even streak: no gaps, no steps, and as long
    /// as the settings say.
    func testPointBecomesAnEvenStreak() throws {
        let r = try makeRenderer()
        let w = 640, h = 360
        // A point three pixels wide, off the centre so zoom and spin move it.
        let cx = 440, cy = 180
        let px = picture(w, h) { x, y in abs(x - cx) <= 1 && abs(y - cy) <= 1 ? Vec3(1, 1, 1) : Vec3(0, 0, 0) }
        let distance = Double(cx - w / 2) + 0.5
        for style in BlurStyle.allCases {
            var blur = BlurSettings()
            blur.style = style
            blur.amount = 50
            let out = try render(r, px, w, h) { $0.blur = blur }
            // How far the point travels, in pixels.
            let length: Double
            switch style {
            case .directional: length = blur.travel * Double(h)
            case .zoom, .spin: length = blur.travel * distance
            }
            XCTAssertGreaterThan(length, 20)
            // The light collected across the streak, at each step along it.
            var profile: [Float] = []
            let steps = Int(length * 0.8 / 2)
            for i in -steps...steps {
                var sum: Float = 0
                for j in -8...8 {
                    let x: Int, y: Int
                    if style == .spin {
                        // Around the centre: mostly up and down here.
                        let angle = Double(i) / distance
                        let reach = distance + Double(j)
                        x = Int((Double(w) / 2 + reach * cos(angle)).rounded(.down))
                        y = Int((Double(h) / 2 + reach * sin(angle)).rounded(.down))
                    } else {
                        x = cx + i
                        y = cy + j
                    }
                    sum += light(pixel(out, w, x, y)).y
                }
                profile.append(sum)
            }
            // The zoom moves the outer end faster, so the streak thins out along it.
            let mean = profile.reduce(0, +) / Float(profile.count)
            let evenness: Float = style == .zoom ? 0.25 : 0.12
            XCTAssertGreaterThan(profile.min()!, mean * (1 - evenness), "\(style) has a gap")
            XCTAssertLessThan(profile.max()!, mean * (1 + evenness), "\(style) has a bright spot")
            // Neighbours are close: no staircase.
            for (a, b) in zip(profile, profile.dropFirst()) {
                XCTAssertLessThan(abs(a - b), mean * 0.1, "\(style) has a step")
            }
            // All of the light is still there.
            var total: Float = 0
            for i in 0..<(w * h) { total += light(Vec3(out[i * 4], out[i * 4 + 1], out[i * 4 + 2])).y }
            XCTAssertEqual(total, 9 * light(Vec3(1, 1, 1)).y, accuracy: 9, "\(style) keeps the light")
        }
    }

    func testBlurTurnsAroundItsCentre() throws {
        let r = try makeRenderer()
        let w = 320, h = 180
        let px = picture(w, h) { x, y in (x / 4 + y / 4) % 2 == 0 ? Vec3(repeating: 0.2) : Vec3(repeating: 0.8) }
        func contrast(_ out: [Float], _ cx: Int, _ cy: Int) -> Float {
            var lo: Float = 1, hi: Float = 0
            for y in (cy - 5)...(cy + 5) {
                for x in (cx - 5)...(cx + 5) {
                    lo = min(lo, pixel(out, w, x, y).x)
                    hi = max(hi, pixel(out, w, x, y).x)
                }
            }
            return hi - lo
        }
        for style in [BlurStyle.zoom, .spin] {
            let out = try render(r, px, w, h) {
                $0.blur.style = style
                $0.blur.amount = 60
                $0.blur.centerX = 0.25
                $0.blur.centerY = 0.3
            }
            XCTAssertGreaterThan(contrast(out, 80, 54), 0.5, "\(style) is sharp at its centre")
            XCTAssertLessThan(contrast(out, 290, 150), 0.3, "\(style) is blurred away from it")
        }
    }

    // MARK: Haze

    func testHazeSpreadsLight() throws {
        let r = try makeRenderer()
        let w = 320, h = 180
        let px = picture(w, h) { x, y in abs(x - 160) < 12 && abs(y - 90) < 12 ? Vec3(1, 0.95, 0.9) : Vec3(repeating: 0.1) }
        let plain = try render(r, px, w, h) { _ in }
        let out = try render(r, px, w, h) { $0.haze.amount = 60 }
        XCTAssertGreaterThan(pixel(out, w, 185, 90).x, pixel(plain, w, 185, 90).x + 0.05, "light spills over")
        XCTAssertGreaterThan(pixel(out, w, 185, 90).x, pixel(out, w, 230, 90).x + 0.02, "and fades with distance")
        XCTAssertLessThan(pixel(out, w, 160, 90).x, pixel(plain, w, 160, 90).x, "the lamp gives up some of it")
        // The edge of the lamp is still sharp.
        XCTAssertGreaterThan(pixel(out, w, 170, 90).x - pixel(out, w, 174, 90).x, 0.2)
        func total(_ image: [Float]) -> Float {
            (0..<(w * h)).reduce(0) { $0 + light(Vec3(image[$1 * 4], image[$1 * 4 + 1], image[$1 * 4 + 2])).x }
        }
        XCTAssertEqual(total(out) / total(plain), 1, accuracy: 0.12, "light is moved, not made")
    }

    // MARK: Colour split

    func testColoursPart() throws {
        let r = try makeRenderer()
        let w = 640, h = 360
        // White lines on black, left and right of the centre.
        let px = picture(w, h) { x, _ in abs(x - 100) < 3 || abs(x - 320) < 3 || abs(x - 540) < 3 ? Vec3(1, 1, 1) : Vec3(0, 0, 0) }
        /// Middle of the light of one channel around a line.
        func middle(_ out: [Float], _ channel: Int, near x0: Int) -> Float {
            var sum: Float = 0, moment: Float = 0
            for x in (x0 - 30)...(x0 + 30) {
                let c = light(pixel(out, w, x, h / 2))
                sum += c[channel]
                moment += c[channel] * Float(x)
            }
            return moment / max(sum, 1e-6)
        }
        let lens = try render(r, px, w, h) { $0.colorSplit.amount = 100 }
        let left = middle(lens, 0, near: 100) - middle(lens, 2, near: 100)
        let centre = middle(lens, 0, near: 320) - middle(lens, 2, near: 320)
        let right = middle(lens, 0, near: 540) - middle(lens, 2, near: 540)
        XCTAssertGreaterThan(abs(left), 2, "red and blue part near the edge")
        XCTAssertEqual(left, -right, accuracy: 0.5, "the same way on both sides, seen from the centre")
        XCTAssertEqual(centre, 0, accuracy: 0.2, "not in the centre")

        let sideways = try render(r, px, w, h) {
            $0.colorSplit.amount = 100
            $0.colorSplit.style = .sideways
        }
        let all = [100, 320, 540].map { middle(sideways, 0, near: $0) - middle(sideways, 2, near: $0) }
        for shift in all {
            XCTAssertGreaterThan(shift, 6)
            XCTAssertEqual(shift, all[0], accuracy: 0.5, "the same everywhere")
        }
        // The spread is continuous: between red and blue every pixel gets some light.
        let from = Int(middle(sideways, 2, near: 320).rounded()), to = Int(middle(sideways, 0, near: 320).rounded())
        for x in from...to {
            let c = light(pixel(sideways, w, x, h / 2))
            XCTAssertGreaterThan(c.x + c.y + c.z, 0.2, "gap at \(x)")
        }
    }

    // MARK: Noise

    private func deviation(_ image: [Float], _ mean: Float) -> Float {
        var sum: Float = 0
        for i in 0..<(image.count / 4) { sum += (image[i * 4 + 1] - mean) * (image[i * 4 + 1] - mean) }
        return (sum / Float(image.count / 4)).squareRoot()
    }

    func testNoiseLivesInTheShadowsAndChangesEveryFrame() throws {
        let r = try makeRenderer()
        let w = 320, h = 180
        func grey(_ v: Float, time: Double?, view: ViewTransform = .identity, target: (Int, Int)? = nil) throws -> [Float] {
            try render(r, solidPixels(width: w, height: h, Vec3(repeating: v)), w, h, time: time, view: view, target: target) {
                $0.noise.amount = 60
                $0.noise.color = 60
            }
        }
        let first = try grey(0.3, time: 1)
        for channel in 0..<3 {
            let mean = (0..<(w * h)).reduce(Float(0)) { $0 + first[$1 * 4 + channel] } / Float(w * h)
            XCTAssertEqual(mean, 0.3, accuracy: 0.003, "brightness and colour stay")
        }
        let strength = deviation(first, 0.3)
        XCTAssertGreaterThan(strength, 0.02)
        XCTAssertGreaterThan(strength, deviation(try grey(0.9, time: 1), 0.9) * 1.8, "stronger in the shadows")

        XCTAssertEqual(first, try grey(0.3, time: 1), "the same frame has the same noise")
        for fps in [24.0, 29.97, 60, 120, 240] {
            let next = try grey(0.3, time: 1 + 1 / fps)
            var product: Float = 0
            for i in 0..<(w * h) { product += (first[i * 4 + 1] - 0.3) * (next[i * 4 + 1] - 0.3) }
            XCTAssertLessThan(abs(product) / Float(w * h) / (strength * strength), 0.03, "a new pattern at \(fps) frames a second")
        }

        // No lattice: the noise is as strong between its grid points as on them.
        var columns = [Float](repeating: 0, count: w)
        for y in 0..<h { for x in 0..<w { let d = first[(y * w + x) * 4 + 1] - 0.3; columns[x] += d * d / Float(h) } }
        let deviations = columns.map { $0.squareRoot() }
        XCTAssertGreaterThan(deviations.min()!, strength * 0.7)
        XCTAssertLessThan(deviations.max()!, strength * 1.35)

        // Seen smaller, fine noise averages out, as it does when the finished file is
        // shown at that size.
        let small = try grey(0.3, time: 1, view: ViewTransform(scale: 0.25, originX: 0, originY: 0), target: (80, 45))
        var averaged = [Float](repeating: 1, count: 80 * 45 * 4)
        for y in 0..<45 { for x in 0..<80 {
            var sum: Float = 0
            for j in 0..<4 { for i in 0..<4 { sum += first[((y * 4 + j) * w + x * 4 + i) * 4 + 1] } }
            averaged[(y * 80 + x) * 4 + 1] = sum / 16
        } }
        let seen = deviation(small, 0.3), wanted = deviation(averaged, 0.3)
        XCTAssertEqual(seen / wanted, 1, accuracy: 0.45, "\(seen) seen, \(wanted) in the file")
    }

    // MARK: Echo

    /// A clip whose frames each have one bright column, one step further along.
    private func clip(_ r: Renderer, frames: Range<Int>, fps: Double, echo: EchoSettings, width w: Int = 256, height h: Int = 32) throws -> [Float] {
        var out: [Float] = []
        for f in frames {
            let px = picture(w, h) { x, _ in x / 2 == f ? Vec3(repeating: 0.9) : Vec3(repeating: 0.05) }
            out = try render(r, px, w, h, time: Double(f) / fps) { $0.echo = echo }
        }
        return out
    }

    func testEchoShowsTheRightFrames() throws {
        var echo = EchoSettings()
        echo.amount = 80
        echo.copies = 3
        for fps in [24.0, 25, 30, 60] {
            let r = try makeRenderer()
            echo.spacing = 30
            let last = Int(fps * 0.6)
            let out = try clip(r, frames: 0..<(last + 1), fps: fps, echo: echo)
            let lit = (0..<128).filter { pixel(out, 256, $0 * 2, 16).x > 0.09 }
            let now = Double(last) / fps
            let expected = [last] + (1...3).map { Int(((now - Double($0) * echo.interval) * fps + 0.03).rounded(.down)) }
            XCTAssertEqual(lit, expected.sorted(), "at \(fps) frames a second")
            // The newest is the brightest, then each is weaker than the one before.
            let strengths = expected.map { pixel(out, 256, $0 * 2, 16).x }
            XCTAssertEqual(strengths, strengths.sorted(by: >))
            XCTAssertGreaterThan(strengths[0], 0.5, "the current frame shows clearest")
        }
    }

    func testEchoLeavesWhatStandsStillAlone() throws {
        let r = try makeRenderer()
        let w = 160, h = 90, px = scene(w, h)
        for profile in [InputProfile.standard, .fLog2] {
            func frame(_ time: Double, echo: Double) throws -> [Float] {
                try render(r, px, w, h, time: time) {
                    $0.input.profile = profile
                    $0.echo.amount = echo
                }
            }
            for i in 0..<20 { _ = try frame(Double(i) / 30, echo: 80) }
            let out = try frame(20.0 / 30, echo: 80), plain = try frame(20.0 / 30, echo: 0)
            // The kept copies hold ten bits a channel. Only a few values next to black, where
            // the display curve is steepest, may move further than the eye can tell.
            let total = zip(out, plain).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
            XCTAssertLessThan(total / Float(out.count), 0.001, "\(profile)")
            let visible = zip(out, plain).filter { abs($0 - $1) > 0.012 }
            XCTAssertLessThan(Double(visible.count) / Double(out.count), 0.001, "\(profile)")
            XCTAssertTrue(visible.allSatisfy { max($0, $1) < 0.15 }, "\(profile)")
        }
    }

    func testEchoAfterAJump() throws {
        let r = try makeRenderer()
        var echo = EchoSettings()
        echo.amount = 80
        echo.copies = 2
        echo.spacing = 30
        _ = try clip(r, frames: 0..<20, fps: 30, echo: echo)
        // Far away in the clip there is nothing to show yet, and nothing from before.
        let jumped = try clip(r, frames: 100..<101, fps: 30, echo: echo)
        XCTAssertEqual((0..<128).filter { pixel(jumped, 256, $0 * 2, 16).x > 0.09 }, [100])
        XCTAssertTrue(r.needsEarlierFrames(for: echo, at: 100.0 / 30, frameDuration: 1.0 / 30))

        // Filled in from the file, the same frame gets its echo.
        let w = 256, h = 32
        for f in [94, 97] {
            let px = picture(w, h) { x, _ in x / 2 == f ? Vec3(repeating: 0.9) : Vec3(repeating: 0.05) }
            let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
            guard let cb = r.commandQueue.makeCommandBuffer() else { return XCTFail("command buffer") }
            try r.keep(FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h), time: Double(f) / 30,
                       echo: echo, current: 100.0 / 30, commandBuffer: cb)
            cb.commit()
            cb.waitUntilCompleted()
        }
        XCTAssertFalse(r.needsEarlierFrames(for: echo, at: 100.0 / 30, frameDuration: 1.0 / 30))
        // A frame further along the same copies are each one too old.
        XCTAssertTrue(r.needsEarlierFrames(for: echo, at: 101.0 / 30, frameDuration: 1.0 / 30))
        let filled = try clip(r, frames: 100..<101, fps: 30, echo: echo)
        XCTAssertEqual((0..<128).filter { pixel(filled, 256, $0 * 2, 16).x > 0.09 }, [94, 97, 100])

        // The first frame of the clip has nothing before it, and does not ask for it.
        XCTAssertFalse(r.needsEarlierFrames(for: echo, at: 0.01, frameDuration: 1.0 / 30))
        // A photo has no echo at all.
        XCTAssertNoThrow(try render(r, scene(64, 36), 64, 36) { $0.echo = echo })
    }

    func testEchoCopiesFitInMemory() {
        for (w, h) in [(5312, 2988), (3840, 2160), (1920, 1080), (1080, 1920), (640, 360)] {
            for count in [10, 40, 100] {
                let size = FrameHistory.copySize(width: w, height: h, count: count)
                XCTAssertLessThanOrEqual(size.width * size.height * 4 * count, FrameHistory.budget)
                XCTAssertLessThanOrEqual(max(size.width, size.height), FrameHistory.longestSide)
                XCTAssertEqual(Double(size.width) / Double(size.height), Double(w) / Double(h), accuracy: 0.02)
            }
        }
        XCTAssertEqual(FrameHistory.copySize(width: 640, height: 360, count: 10).width, 640, "small clips are kept whole")
    }

    // MARK: Viewer and file

    /// What the viewer shows is what gets exported: the same frame through a panned view
    /// at 100%, and through a view at half size.
    func testViewerShowsWhatIsExported() throws {
        let r = try makeRenderer()
        let w = 320, h = 180, px = scene(w, h)
        for (name, set) in each {
            let whole = try render(r, px, w, h, time: 2.5, set)
            let panned = try render(r, px, w, h, time: 2.5, view: ViewTransform(scale: 1, originX: -40, originY: -20), target: (200, 100), set)
            var difference: Float = 0
            for y in 0..<100 {
                for x in 0..<200 {
                    let a = pixel(whole, w, x + 40, y + 20), b = pixel(panned, 200, x, y)
                    difference = max(difference, abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
                }
            }
            XCTAssertLessThan(difference, 0.012, "\(name) at 100%")

            guard name != "noise" else { continue }
            let half = try render(r, px, w, h, time: 2.5, view: ViewTransform(scale: 0.5, originX: 0, originY: 0), target: (160, 90), set)
            var sum: Float = 0
            for y in 0..<90 {
                for x in 0..<160 {
                    var a = Vec3(0, 0, 0)
                    for (i, j) in [(0, 0), (1, 0), (0, 1), (1, 1)] { a += pixel(whole, w, x * 2 + i, y * 2 + j) }
                    let d = a / 4 - pixel(half, 160, x, y)
                    sum += (abs(d.x) + abs(d.y) + abs(d.z)) / 3
                }
            }
            XCTAssertLessThan(sum / Float(160 * 90), 0.012, "\(name) at half size")
        }
    }
}
