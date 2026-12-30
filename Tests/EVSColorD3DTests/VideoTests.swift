import EVSColorCore
import XCTest
@testable import EVSColorD3D

/// What the renderer does for video: frames that follow one another, frames as two
/// planes, and the planes of a movie that is written.
final class VideoTests: XCTestCase {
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

    private func render(_ r: Renderer, _ px: [Float], _ w: Int, _ h: Int, time: Double? = nil,
                        _ configure: (inout GradeSettings) -> Void) throws -> [Float] {
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        var settings = GradeSettings()
        configure(&settings)
        var options = FrameOptions(settings: settings)
        options.ditherAmplitude = 0
        options.time = time
        let target = try r.makeOutputTexture(width: w, height: h)
        try r.encode(source: FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h), options: options, view: .identity, target: target)
        return Renderer.readPixels(target)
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
            try r.keep(FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h), time: Double(f) / 30, echo: echo, current: 100.0 / 30)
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

    /// This one needs no graphics.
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

    // MARK: Frames as planes

    /// Bars as a decoder delivers them, put on the graphics card the way the app does.
    private func bars(_ r: Renderer, width w: Int, height h: Int) throws -> FrameSource {
        let barWidth = w / testBars.count
        var luma = [UInt16](repeating: 0, count: w * h)
        var chroma = [UInt16](repeating: 0, count: (w / 2) * (h / 2) * 2)
        for y in 0..<h {
            for x in 0..<w {
                luma[y * w + x] = UInt16(testBars[min(x / barWidth, testBars.count - 1)].y << 6)
            }
        }
        for y in 0..<(h / 2) {
            for x in 0..<(w / 2) {
                let bar = testBars[min(x * 2 / barWidth, testBars.count - 1)]
                chroma[(y * (w / 2) + x) * 2] = UInt16(bar.cb << 6)
                chroma[(y * (w / 2) + x) * 2 + 1] = UInt16(bar.cr << 6)
            }
        }
        let textures = VideoTextures(device: r.device)
        let written = luma.withUnsafeBytes { lumaBytes in
            chroma.withUnsafeBytes { chromaBytes in
                textures.write(luma: lumaBytes, lumaRowBytes: w * 2, width: w, height: h,
                               chroma: chromaBytes, chromaRowBytes: (w / 2) * 4, chromaWidth: w / 2, chromaHeight: h / 2)
            }
        }
        XCTAssertTrue(written)
        let rows = YCbCr.toRGBRows(matrix: .bt709, bitDepth: 10, containerBits: 16, fullRange: false)
        return try XCTUnwrap(textures.source(rows: rows, chromaOffset: SIMD2(0, 0), quarterTurns: 0, primaries: .rec709))
    }

    /// A frame of a clip goes through the renderer and comes out as the planes of a
    /// movie: what was in the file is what is written, to within a code of ten bits.
    func testAFrameComesOutAsThePlanesOfAMovie() throws {
        let r = try makeRenderer()
        let w = 64, h = 32
        let source = try bars(r, width: w, height: h)
        let output = try VideoOutput(renderer: r, width: w, height: h)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        options.background = 0
        options.time = 0
        for bits in [10, 8] {
            let rows = YCbCr.fromRGBRows(matrix: .bt709, bitDepth: bits, containerBits: 16, fullRange: false)
            let planes = try output.render(r, source: source, options: options, rows: rows)
            XCTAssertEqual(planes.luma.count, w * h * 2)
            XCTAssertEqual(planes.chroma.count, (w / 2) * (h / 2) * 4)
            func sample(_ bytes: [UInt8], _ index: Int) -> Int {
                Int(bytes[index * 2]) | Int(bytes[index * 2 + 1]) << 8
            }
            let barWidth = w / testBars.count
            for (index, bar) in testBars.enumerated() {
                // The middle of a bar, away from where two of them meet.
                let x = index * barWidth + barWidth / 2, y = h / 2
                let shift = 16 - bits, scale = bits == 10 ? 1.0 : 0.25
                let luma = Double(sample(planes.luma, y * w + x)) / Double(1 << shift)
                let cb = Double(sample(planes.chroma, ((y / 2) * (w / 2) + x / 2) * 2)) / Double(1 << shift)
                let cr = Double(sample(planes.chroma, ((y / 2) * (w / 2) + x / 2) * 2 + 1)) / Double(1 << shift)
                XCTAssertEqual(luma, Double(bar.y) * scale, accuracy: 1.5 * max(scale, 0.5), "luma of bar \(index) at \(bits) bits")
                XCTAssertEqual(cb, Double(bar.cb) * scale, accuracy: 1.5 * max(scale, 0.5), "Cb of bar \(index) at \(bits) bits")
                XCTAssertEqual(cr, Double(bar.cr) * scale, accuracy: 1.5 * max(scale, 0.5), "Cr of bar \(index) at \(bits) bits")
            }
        }
    }

    /// A frame of another size takes the place of the one before it.
    func testVideoTexturesFollowTheSizeOfTheFrame() throws {
        let r = try makeRenderer()
        let small = try bars(r, width: 64, height: 32)
        XCTAssertEqual(small.displayWidth, 64)
        let large = try bars(r, width: 128, height: 64)
        XCTAssertEqual(large.displayWidth, 128)
        XCTAssertEqual(large.displayHeight, 64)
    }

    // MARK: Time

    /// A camera that shakes moves the picture from frame to frame, and the same frame
    /// looks the same whenever it is drawn.
    func testAShakingCameraFollowsTheTimeOfTheFrame() throws {
        let r = try makeRenderer()
        let w = 160, h = 90, px = scene(w, h)
        func frame(_ time: Double?) throws -> [Float] {
            try render(r, px, w, h, time: time) {
                $0.shake.amount = 80
            }
        }
        let first = try frame(0.5), again = try frame(0.5), later = try frame(0.9)
        XCTAssertEqual(first, again)
        let moved = zip(first, later).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(first.count)
        XCTAssertGreaterThan(moved, 0.002, "the picture has moved between two frames")
    }
}
