import EVSColorCore
import Metal
import XCTest
@testable import EVSColorRender

/// Camera shake, glitch, old film and light leaks.
final class StyleTests: XCTestCase {
    private let w = 320, h = 180

    /// Smooth, with a different colour everywhere, so that a pixel tells where it is from.
    private func ramp(_ x: Double, _ y: Double) -> Vec3 {
        Vec3(0.15 + 0.6 * Float(x), 0.2 + 0.5 * Float(y), 0.5)
    }

    private func picture(_ color: (Int, Int) -> Vec3) -> [Float] {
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

    private func scene() -> [Float] {
        picture { x, y in ramp((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h)) }
    }

    private func detailed() -> [Float] {
        picture { x, y in
            (x / 11 + y / 7) % 3 == 0 ? Vec3(0.9, 0.7, 0.2) : Vec3(0.2, 0.25 + 0.4 * Float(x) / Float(w), 0.5)
        }
    }

    private func render(_ r: Renderer, _ px: [Float], time: Double?, scale: Double = 1, holdStill: Bool = false, _ configure: (inout GradeSettings) -> Void) throws -> [Float] {
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        var settings = GradeSettings()
        configure(&settings)
        var options = FrameOptions(settings: settings)
        options.ditherAmplitude = 0
        options.time = time
        options.holdStill = holdStill
        let target = try r.makeOutputTexture(width: Int(Double(w) * scale), height: Int(Double(h) * scale))
        guard let cb = r.commandQueue.makeCommandBuffer() else { throw RendererError.resource("command buffer") }
        try r.encode(commandBuffer: cb, source: FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h),
                     options: options, view: ViewTransform(scale: scale, originX: 0, originY: 0), target: target)
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        return Renderer.readPixels(target)
    }

    private func worst(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $1.0.isNaN || $1.1.isNaN ? .infinity : max($0, abs($1.0 - $1.1)) }
    }

    private func mean(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count)
    }

    private let all: (inout GradeSettings) -> Void = {
        $0.shake.amount = 80
        $0.glitch.amount = 80
        $0.film.dust = 80
        $0.film.flicker = 80
        $0.film.wobble = 80
        $0.leaks.amount = 80
    }

    func testSwitchedOffStylesChangeNothing() throws {
        let r = try Renderer(), px = detailed()
        let plain = try render(r, px, time: 1.2) { _ in }
        let off = try render(r, px, time: 1.2) {
            self.all(&$0)
            $0.shake.enabled = false
            $0.glitch.enabled = false
            $0.film.enabled = false
            $0.leaks.enabled = false
        }
        XCTAssertEqual(worst(plain, off), 0)
    }

    /// The picture is where the camera points, at every moment.
    func testShakeMovesThePicture() throws {
        let r = try Renderer(), px = scene()
        let aspect = Double(w) / Double(h)
        for (style, time) in [(ShakeStyle.handheld, 2.6), (.handheld, 7.3), (.hits, 4.02), (.hits, 0.6)] {
            let configure: (inout GradeSettings) -> Void = {
                $0.shake.amount = 90
                $0.shake.style = style
            }
            var settings = GradeSettings()
            configure(&settings)
            let pose = EffectMotion.pose(settings, at: time)
            let shown = EffectMotion.crop(for: EffectMotion.furthest(settings), aspect: aspect)
            let out = try render(r, px, time: time, configure)
            var off: Float = 0
            // The motion blur is even to both sides, so on a ramp it changes nothing.
            for y in stride(from: 40, to: h - 40, by: 10) {
                for x in stride(from: 40, to: w - 40, by: 10) {
                    let px = ((Double(x) + 0.5) / Double(w) - 0.5) * aspect * shown, py = ((Double(y) + 0.5) / Double(h) - 0.5) * shown
                    let qx = px * cos(pose.angle) - py * sin(pose.angle) + pose.x, qy = px * sin(pose.angle) + py * cos(pose.angle) + pose.y
                    let expected = ramp(qx / aspect + 0.5, qy + 0.5), i = (y * w + x) * 4
                    off = max(off, abs(out[i] - expected.x), abs(out[i + 1] - expected.y))
                }
            }
            XCTAssertLessThan(off, 0.006, "\(style) at \(time)")
        }
        // While a mask is worked on the camera rests.
        for style in ShakeStyle.allCases {
            let still = try render(r, px, time: 0.6, holdStill: true) {
                $0.shake.amount = 90
                $0.shake.style = style
                $0.film.wobble = 100
            }
            XCTAssertEqual(worst(try render(r, px, time: 0.6) { _ in }, still), 0)
        }
        // A photo has no time to shake in.
        XCTAssertEqual(worst(try render(r, px, time: nil) { _ in }, try render(r, px, time: nil) { $0.shake.amount = 90 }), 0)
    }

    /// A knock smears the picture; a calm moment between them leaves it sharp.
    func testHitsBlur() throws {
        let r = try Renderer()
        let px = picture { x, _ in x % 16 < 8 ? Vec3(0.8, 0.8, 0.8) : Vec3(0.2, 0.2, 0.2) }
        var shake = ShakeSettings()
        shake.style = .hits
        shake.amount = 100
        func speed(_ t: Double) -> Double {
            let a = EffectMotion.shake(shake, at: t - 1 / 120.0), b = EffectMotion.shake(shake, at: t + 1 / 120.0)
            return abs(b.x - a.x)
        }
        /// The hardest edge left.
        func edge(_ t: Double) throws -> Float {
            let out = try render(r, px, time: t) { $0.shake = shake }
            let row = (40..<(w - 40)).map { out[(h / 2 * w + $0) * 4] }
            return zip(row, row.dropFirst()).map { abs($0 - $1) }.max()!
        }
        let times = (0..<900).map { Double($0) / 60 }
        let knock = times.max { speed($0) < speed($1) }!, calm = times.min { speed($0) < speed($1) }!
        XCTAssertGreaterThan(try edge(calm), 0.25)
        XCTAssertLessThan(try edge(knock), try edge(calm) * 0.7)
    }

    /// Stray light only ever adds, most at the edges, and red first.
    func testLeaksAddLight() throws {
        let r = try Renderer(), px = picture { _, _ in Vec3(0.2, 0.2, 0.2) }
        var added = Vec3(0, 0, 0)
        for time in [0.0, 2.5, 9.0] {
            let out = try render(r, px, time: time) { $0.leaks.amount = 60 }
            for i in stride(from: 0, to: out.count, by: 4) {
                XCTAssertGreaterThan(min(out[i], out[i + 1], out[i + 2]), 0.198)
                added += Vec3(out[i], out[i + 1], out[i + 2]) - Vec3(0.2, 0.2, 0.2)
            }
        }
        added /= Float(w * h * 3)
        XCTAssertGreaterThan(added.x, 0.02)
        XCTAssertGreaterThan(added.x, added.y * 1.5)
        XCTAssertGreaterThan(added.y, added.z)
    }

    func testFlickerChangesTheLight() throws {
        let r = try Renderer(), px = picture { _, _ in Vec3(0.4, 0.4, 0.4) }
        var film = FilmSettings()
        film.flicker = 100
        for time in [0.5, 1.0, 1.5, 2.0] {
            let out = try render(r, px, time: time) { $0.film = film }[(h / 2 * w + w / 2) * 4]
            let stops = EffectMotion.flicker(film, at: time)
            XCTAssertEqual(Double(out), 0.4 * pow(2, stops * 1.15 / 2.2), accuracy: 0.02)
        }
        XCTAssertEqual(try render(r, px, time: nil) { $0.film = film }[0], 0.4, accuracy: 0.003, "a photo does not flicker")
    }

    /// Every mark lands where it should, and nothing else on the frame changes.
    func testDustIsWhereItShouldBe() throws {
        let r = try Renderer(), px = picture { _, _ in Vec3(0.5, 0.5, 0.5) }
        var film = FilmSettings()
        film.dust = 100
        let aspect = Double(w) / Double(h)
        var found = 0
        for frame in 0..<24 {
            let time = (Double(frame) + 0.5) / 24
            let marks = EffectMotion.filmMarks(film, at: time, aspect: aspect)
            let out = try render(r, px, time: time) { $0.film = film }
            for y in 0..<h {
                for x in 0..<w where abs(out[(y * w + x) * 4] - 0.5) > 0.02 {
                    let qx = ((Double(x) + 0.5) / Double(w) - 0.5) * aspect, qy = (Double(y) + 0.5) / Double(h) - 0.5
                    let near = marks.contains { m in
                        // A scratch is as long as it says, and leans as much as it says.
                        m.kind == .scratch
                            ? abs(qx - m.x - m.angle * (qy - m.y)) < 0.02 && abs(qy - m.y) < m.size + 0.01
                            : hypot(qx - m.x, qy - m.y) < m.size * 1.9 + 0.03
                    }
                    XCTAssertTrue(near, "something at \(x),\(y) in frame \(frame)")
                    found += 1
                }
            }
        }
        XCTAssertGreaterThan(found, 200)
    }

    /// Between bursts a digital glitch leaves the picture exactly alone; tape is always tape.
    func testGlitch() throws {
        let r = try Renderer(), px = detailed()
        let glitch = GlitchSettings.starting
        let times = (0..<600).map { Double($0) / 30 }
        let calm = times.first { EffectMotion.burst(glitch, at: $0).strength == 0 }!
        let worstMoment = times.max { EffectMotion.burst(glitch, at: $0).strength < EffectMotion.burst(glitch, at: $1).strength }!
        let plain = try render(r, px, time: calm) { _ in }
        XCTAssertLessThan(worst(plain, try render(r, px, time: calm) { $0.glitch = glitch }), 0.002)
        let broken = try render(r, px, time: worstMoment) { $0.glitch = glitch }
        XCTAssertGreaterThan(mean(plain, broken), 0.01)
        XCTAssertEqual(worst(broken, try render(r, px, time: worstMoment) { $0.glitch = glitch }), 0, "the same moment, the same picture")
        let tape = try render(r, px, time: calm) {
            $0.glitch = glitch
            $0.glitch.style = .tape
        }
        XCTAssertGreaterThan(mean(plain, tape), 0.01)
        // On a photo there is something to see at once.
        XCTAssertGreaterThan(mean(plain, try render(r, px, time: nil) { $0.glitch = glitch }), 0.005)
    }

    /// A scratch shows where it should, as the light or the dark line it is, and uneven
    /// along its length.
    func testScratchesAreDrawn() throws {
        let r = try Renderer(), px = picture { _, _ in Vec3(0.5, 0.5, 0.5) }
        var film = FilmSettings()
        film.dust = 100
        film.size = 100
        let aspect = Double(w) / Double(h)
        var light = 0, dark = 0
        for frame in 0..<144 {
            let time = (Double(frame) + 0.5) / 24
            // One that runs from top to bottom, is strong, and is well inside the picture.
            let scratch = EffectMotion.filmMarks(film, at: time, aspect: aspect).first {
                $0.kind == .scratch && $0.size > 0.6 && abs($0.strength) > 0.4 && abs($0.x) < aspect / 2 - 0.05
            }
            guard let m = scratch else { continue }
            let out = try render(r, px, time: time) { $0.film = film }
            var lighter = 0, darker = 0
            var weakest = Float.infinity, strongest: Float = 0
            for y in 0..<h {
                let qy: Double = (Double(y) + 0.5) / Double(h) - 0.5
                let qx: Double = m.x + m.angle * (qy - m.y)
                let x = Int((qx / aspect + 0.5) * Double(w))
                // The strongest change on the line or right beside it.
                var most: Float = 0
                for near in max(x - 1, 0)...min(x + 1, w - 1) {
                    let change: Float = out[(y * w + near) * 4] - 0.5
                    if abs(change) > abs(most) {
                        most = change
                    }
                }
                if abs(most) > 0.004 {
                    lighter += most > 0 ? 1 : 0
                    darker += most < 0 ? 1 : 0
                    weakest = min(weakest, abs(most))
                    strongest = max(strongest, abs(most))
                }
            }
            XCTAssertGreaterThan(lighter + darker, h / 20, "frame \(frame)")
            XCTAssertGreaterThan(m.strength > 0 ? lighter : darker, (lighter + darker) * 6 / 10, "frame \(frame)")
            XCTAssertLessThan(weakest, strongest * 0.7, "frame \(frame): a ruled line")
            light += m.strength > 0 ? 1 : 0
            dark += m.strength < 0 ? 1 : 0
        }
        XCTAssertGreaterThan(light, 5)
        XCTAssertGreaterThan(dark, 2)
    }

    /// Size makes the damage finer or coarser without making it much more or less.
    func testSizeOfGlitchFilmAndLeaks() throws {
        let r = try Renderer(), px = detailed()
        let plain = try render(r, px, time: nil) { _ in }
        for style in GlitchStyle.allCases {
            var pictures: [[Float]] = []
            for size in [0.0, 50, 100] {
                pictures.append(try render(r, px, time: nil) {
                    $0.glitch.amount = 70
                    $0.glitch.style = style
                    $0.glitch.size = size
                })
            }
            let usual = mean(plain, pictures[1])
            XCTAssertGreaterThan(mean(pictures[0], pictures[1]), 0.002, "\(style) fine")
            XCTAssertGreaterThan(mean(pictures[2], pictures[1]), 0.002, "\(style) coarse")
            for picture in pictures {
                XCTAssertGreaterThan(mean(plain, picture), usual * 0.25, "\(style): about as much of it at any size")
                XCTAssertLessThan(mean(plain, picture), usual * 4, "\(style)")
            }
        }
        // The default is what a grade saved before there was a Size looks like.
        let before = try render(r, px, time: nil) { $0.glitch.amount = 70 }
        let same = try render(r, px, time: nil) {
            $0.glitch.amount = 70
            $0.glitch.size = 50
        }
        XCTAssertEqual(worst(before, same), 0)

        // Larger dust covers more of the picture.
        let grey = picture { _, _ in Vec3(0.5, 0.5, 0.5) }
        func covered(_ size: Double) throws -> Int {
            var count = 0
            for frame in 0..<8 {
                let out = try render(r, grey, time: (Double(frame) + 0.5) / 24) {
                    $0.film.dust = 100
                    $0.film.size = size
                }
                for i in stride(from: 0, to: out.count, by: 4) where abs(out[i] - 0.5) > 0.02 {
                    count += 1
                }
            }
            return count
        }
        let small = try covered(0), usual = try covered(50), large = try covered(100)
        XCTAssertGreaterThan(usual, small)
        XCTAssertGreaterThan(large, usual * 2)

        // And larger leaks light more of it.
        let dim = picture { _, _ in Vec3(0.2, 0.2, 0.2) }
        func lit(_ size: Double) throws -> Float {
            var sum: Float = 0
            for time in [0.5, 2, 4, 7, 11] {
                let out = try render(r, dim, time: time) {
                    $0.leaks.amount = 60
                    $0.leaks.size = size
                }
                var total: Float = 0
                for i in stride(from: 0, to: out.count, by: 4) {
                    total += out[i]
                }
                sum += total / Float(w * h)
            }
            return sum / 5
        }
        let little = try lit(0), some = try lit(50), much = try lit(100)
        XCTAssertGreaterThan(some, little)
        XCTAssertGreaterThan(much, some + 0.005)
    }

    /// At another size on screen the same thing happens in the same place.
    func testStylesLookTheSameAtAnySize() throws {
        let r = try Renderer(), px = scene()
        let sets: [(String, (inout GradeSettings) -> Void)] = [
            ("shake", { $0.shake.amount = 80 }), ("hits", { $0.shake.amount = 80; $0.shake.style = .hits }),
            ("leaks", { $0.leaks.amount = 80 }), ("glitch", { $0.glitch.amount = 80; $0.glitch.frequency = 100 }),
            ("tape", { $0.glitch.amount = 50; $0.glitch.style = .tape }), ("film", { $0.film = .starting }),
        ]
        for (name, configure) in sets {
            for time in [0.7, 3.1] {
                let full = try render(r, px, time: time, configure), half = try render(r, px, time: time, scale: 0.5, configure)
                var sum: Float = 0
                for y in 0..<(h / 2) {
                    for x in 0..<(w / 2) {
                        for c in 0..<3 {
                            let a = full[(y * 2 * w + x * 2) * 4 + c] + full[(y * 2 * w + x * 2 + 1) * 4 + c]
                            let b = full[((y * 2 + 1) * w + x * 2) * 4 + c] + full[((y * 2 + 1) * w + x * 2 + 1) * 4 + c]
                            sum += abs((a + b) / 4 - half[(y * (w / 2) + x) * 4 + c])
                        }
                    }
                }
                XCTAssertLessThan(sum / Float(w * h / 4 * 3), 0.012, "\(name) at \(time)")
            }
        }
    }

    /// Everything at once, over and over, without a hole in the picture.
    func testAllTogether() throws {
        let r = try Renderer(), px = detailed()
        // A frame that does not know its own time still gets a picture.
        for time in [Double.nan, .infinity, -3] {
            XCTAssertEqual(worst(try render(r, px, time: time, self.all), try render(r, px, time: 0, self.all)), 0)
        }
        for i in 0..<12 {
            let out = try render(r, px, time: Double(i) * 0.41) {
                self.all(&$0)
                $0.glitch.style = i % 2 == 0 ? .digital : .tape
                $0.blur.amount = 10
                $0.haze.amount = 30
                $0.colorSplit.amount = 20
                $0.noise.amount = 30
            }
            XCTAssertFalse(out.contains { $0.isNaN || $0 < 0 || $0 > 1 })
            XCTAssertGreaterThan(out.reduce(0, +) / Float(out.count), 0.3)
        }
    }
}
