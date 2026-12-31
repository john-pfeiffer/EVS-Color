import EVSColorCore
import XCTest
@testable import EVSColorD3D

/// The Mac's renderer tests, run against the Direct3D renderer: the same pictures in,
/// the same numbers expected. Kept in step with `EVSColorRenderTests/RendererTests.swift`.
final class RendererTests: XCTestCase {
    func testShadersCompileAndUniformLayoutMatches() throws {
        let r = try makeRenderer()
        XCTAssertEqual(try r.shaderUniformSize(), GradeUniforms.byteCount,
                       "the Direct3D uniform block and the Swift packing disagree about size")
    }

    // MARK: GPU vs CPU reference

    /// Renders random colours through the shader and compares every pixel with the
    /// CPU reference pipeline.
    ///
    /// - Parameter range: what white is in the source. Above 1 for the light of a scene,
    ///   as a developed raw file holds it.
    func checkParity(_ name: String, _ settings: GradeSettings, tech: CubeLUT? = nil, look: CubeLUT? = nil,
                     range: Float = 1, tolerance: Float = 0.003, file: StaticString = #filePath, line: UInt = #line) throws {
        let r = try makeRenderer()
        r.setTechLUT(tech)
        r.setLookLUT(look)
        let w = 48, h = 32
        var pixels = randomPixels(width: w, height: h)
        if range != 1 {
            for i in 0..<(w * h) {
                // More of the dark values, where most of a scene is.
                for c in 0..<3 {
                    pixels[i * 4 + c] = powf(pixels[i * 4 + c], 2.2) * range
                }
            }
        }
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: pixels)
        let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h)
        var options = FrameOptions(settings: settings)
        options.ditherAmplitude = 0
        let out = Renderer.readPixels(try r.renderImage(source: source, options: options))
        let reference = ReferencePipeline(settings: settings, aspect: source.aspect, techLUT: tech, lookLUT: look)

        var worst: Float = 0
        var worstInfo = ""
        for y in 0..<h {
            for x in 0..<w {
                let src = pixel(pixels, w, x, y)
                let uv = Vec2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h))
                let expected = reference.grade(src, uv: uv)
                let got = pixel(out, w, x, y)
                let e = max(abs(got.x - expected.x), max(abs(got.y - expected.y), abs(got.z - expected.z)))
                if e > worst || e.isNaN {
                    worst = e.isNaN ? .infinity : e
                    worstInfo = "at (\(x),\(y)) src \(src) expected \(expected) got \(got)"
                }
            }
        }
        XCTAssertLessThan(worst, tolerance, "\(name): GPU differs from reference \(worstInfo)", file: file, line: line)
    }

    func testParityDefault() throws {
        try checkParity("default", GradeSettings())
    }

    func testParityBasicSliders() throws {
        var s = GradeSettings()
        s.basic.exposure = 0.6
        s.basic.temperature = 25
        s.basic.tint = -15
        s.basic.contrast = 30
        s.basic.highlights = -40
        s.basic.shadows = 35
        s.basic.whites = 20
        s.basic.blacks = -25
        s.basic.saturation = 20
        s.basic.vibrance = 40
        try checkParity("basic sliders", s)

        var neg = GradeSettings()
        neg.basic.exposure = -1.2
        neg.basic.contrast = -50
        neg.basic.highlights = 60
        neg.basic.shadows = -60
        neg.basic.whites = -40
        neg.basic.blacks = 40
        neg.basic.saturation = -60
        neg.basic.vibrance = -50
        try checkParity("negative sliders", neg)
    }

    func testParityWheels() throws {
        var s = GradeSettings()
        s.wheels.shadows = ColorWheel(x: -0.4, y: -0.3, level: -20)
        s.wheels.midtones = ColorWheel(x: 0.2, y: 0.5, level: 30)
        s.wheels.highlights = ColorWheel(x: 0.5, y: 0.1, level: 15)
        try checkParity("wheels", s)
    }

    func testParityMixer() throws {
        var one = GradeSettings()
        one.mixer.orange = MixerAdjustment(hue: 60, saturation: 30, brightness: -40)
        try checkParity("one colour", one)

        var all = GradeSettings()
        for (i, band) in MixerBand.allCases.enumerated() {
            all.mixer[band] = MixerAdjustment(
                hue: [40.0, -60, 80, -30, 55, -75, 20, -45][i],
                saturation: [-50.0, 40, -80, 60, 0, 30, -20, 70][i],
                brightness: [30.0, -60, 0, 45, -80, 20, 60, -35][i])
        }
        try checkParity("every colour", all)

        var far = GradeSettings()
        for band in MixerBand.allCases {
            far.mixer[band] = MixerAdjustment(hue: 100, saturation: 100, brightness: 100)
        }
        try checkParity("as far as it goes", far, tolerance: 0.004)
        for band in MixerBand.allCases {
            far.mixer[band] = MixerAdjustment(hue: -100, saturation: -100, brightness: -100)
        }
        try checkParity("and the other way", far)

        // With everything else in the grade around it, and a mask after it.
        var mixed = all
        mixed.basic.contrast = 25
        mixed.basic.saturation = 30
        mixed.basic.vibrance = -20
        mixed.wheels.midtones = ColorWheel(x: 0.2, y: -0.3, level: 10)
        var mask = MaskLayer(shape: .radial, name: "Mask")
        mask.exposure = 0.6
        mask.saturation = 40
        mask.lumaEnabled = true
        mask.lumaLow = 30
        mixed.masks = [mask]
        try checkParity("in a full grade", mixed)
    }

    /// The mixer changes the colour it is told to and no other.
    func testMixerMovesOneColour() throws {
        let r = try makeRenderer()
        let w = 16, h = 8
        // Four columns: orange, blue, grey, green.
        let colours: [Vec3] = [Vec3(0.8, 0.5, 0.2), Vec3(0.2, 0.3, 0.8), Vec3(0.5, 0.5, 0.5), Vec3(0.25, 0.7, 0.3)]
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) {
            let c = colours[(i % w) / 4]
            pixels[i * 4] = c.x
            pixels[i * 4 + 1] = c.y
            pixels[i * 4 + 2] = c.z
        }
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: pixels)
        let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h)
        func render(_ configure: (inout GradeSettings) -> Void) throws -> [Vec3] {
            var settings = GradeSettings()
            configure(&settings)
            var options = FrameOptions(settings: settings)
            options.ditherAmplitude = 0
            let out = Renderer.readPixels(try r.renderImage(source: source, options: options))
            return (0..<4).map { pixel(out, w, $0 * 4 + 1, h / 2) }
        }
        let plain = try render { _ in }
        let moved = try render { $0.mixer.orange.hue = 100 }
        // Orange has become yellow: as much green as red.
        XCTAssertEqual(moved[0].x, moved[0].y, accuracy: 0.01)
        XCTAssertGreaterThan(moved[0].y, plain[0].y + 0.03)
        XCTAssertLessThan(moved[0].x, plain[0].x - 0.1)
        XCTAssertLessThan(moved[0].z, moved[0].x - 0.3)
        for i in 1..<4 {
            XCTAssertEqual(moved[i].x, plain[i].x, accuracy: 0.002)
            XCTAssertEqual(moved[i].y, plain[i].y, accuracy: 0.002)
            XCTAssertEqual(moved[i].z, plain[i].z, accuracy: 0.002)
        }
    }

    func testParityLogProfiles() throws {
        for profile in [InputProfile.fLog, .fLog2, .gpLog, .goProFlat] {
            var s = GradeSettings()
            s.input.profile = profile
            s.basic.exposure = 0.4
            s.basic.temperature = -20
            s.basic.contrast = 15
            try checkParity("built-in \(profile)", s)
        }
        var g = GradeSettings()
        g.input.profile = .gpLog
        g.input.gamut = .rec2020
        try checkParity("gp-log rec2020", g)
    }

    func testParityRawPictureControls() throws {
        // A developed raw file is linear light, with white well above 1.
        for control in [PictureControl.standard, .vivid, .landscape, .monochromeRed] {
            var s = GradeSettings()
            s.input.profile = .nikonRaw
            s.input.pictureControl = control
            let lut = try XCTUnwrap(s.input.rawConversion(chosen: nil))
            try checkParity("raw \(control)", s, tech: lut, range: 2.6)
            s.basic.exposure = -0.8
            s.basic.temperature = 25
            s.basic.contrast = 20
            s.basic.saturation = 10
            try checkParity("raw \(control), graded", s, tech: lut, range: 2.6)
        }

        // Until its LUT is there, the app's own curve stands in.
        var plain = GradeSettings()
        plain.input.profile = .nikonRaw
        try checkParity("raw without its LUT", plain, range: 2.6)

        // A conversion LUT that was chosen comes after the Picture Control.
        let chosen = CubeLUT.generate(size: 17, title: "chosen") { c in
            Vec3(powf(c.x, 0.8), c.y * 0.9 + c.z * 0.1, powf(c.z, 1.2))
        }
        var both = GradeSettings()
        both.input.profile = .nikonRaw
        both.input.pictureControl = .neutral
        both.input.conversion = .lut
        both.input.conversionLUT = "chosen"
        let combined = try XCTUnwrap(both.input.rawConversion(chosen: chosen))
        try checkParity("raw, Picture Control and a LUT", both, tech: combined, range: 2.6)
    }

    func testRawPictureControlOnTheGPUIsTheControlItself() throws {
        // Not only the same as the reference: what the Picture Control gives for the
        // light itself, to within what a 65-point table costs.
        let r = try makeRenderer()
        var s = GradeSettings()
        s.input.profile = .nikonRaw
        s.input.pictureControl = .standard
        r.setTechLUT(s.input.rawConversion(chosen: nil))
        let w = 16, h = 16
        for (scene, name) in [(Vec3(repeating: 0.18), "mid grey"), (Vec3(repeating: 0.02), "shadow"),
                              (Vec3(repeating: RawDevelop.sceneWhite), "white"), (Vec3(0.4, 0.2, 0.1), "orange")] {
            let out = try render(r, solidPixels(width: w, height: h, scene), w, h) { $0.settings = s }
            assertColor(pixel(out, w, 8, 8), PictureControl.standard.render(scene), accuracy: 0.006, name)
        }
    }

    func testParityTechnicalLUT() throws {
        // A LUT with strong channel mixing and a non-default domain, so mistakes in
        // axis order, interpolation or domain scaling all show up.
        var tech = CubeLUT.generate(size: 33, title: "tech") { c in
            Vec3(powf(c.x, 0.6) * 0.9 + c.y * 0.1, powf(c.y, 0.8) * 0.8 + c.z * 0.2, powf(c.z, 1.4) * 0.7 + c.x * 0.3)
        }
        var s = GradeSettings()
        s.input.profile = .fLog
        s.input.conversion = .lut
        s.input.conversionLUT = "tech"
        s.basic.exposure = 0.5
        try checkParity("f-log + technical LUT", s, tech: tech)

        tech.domainMin = Vec3(0.05, 0.0, 0.1)
        tech.domainMax = Vec3(0.95, 1.0, 0.9)
        try checkParity("technical LUT with domain", s, tech: tech)

        var std = GradeSettings()
        std.input.conversion = .lut
        std.input.conversionLUT = "tech"
        try checkParity("standard + technical LUT", std, tech: tech)
    }

    func testParityLookLUT() throws {
        let look = CubeLUT.generate(size: 17, title: "look") { c in
            Vec3(c.z * 0.3 + c.x * 0.7, c.y * c.y, 1 - c.x * 0.5)
        }
        var s = GradeSettings()
        s.look.lut = "look"
        s.look.intensity = 60
        s.basic.contrast = 20
        try checkParity("look LUT", s, look: look)
        // Odd size at full strength.
        let small = CubeLUT.generate(size: 5) { c in Vec3(c.y, c.z, c.x) }
        s.look.intensity = 100
        try checkParity("small look LUT", s, look: small)
    }

    func testParityMasks() throws {
        var s = GradeSettings()
        var radial = MaskLayer(shape: .radial, name: "radial")
        radial.centerX = 0.3
        radial.centerY = 0.4
        radial.radiusX = 0.35
        radial.radiusY = 0.2
        radial.rotation = 30
        radial.feather = 60
        radial.exposure = 0.8
        radial.saturation = 40

        var linear = MaskLayer(shape: .linear, name: "linear")
        linear.centerY = 0.6
        linear.radiusX = 0.3
        linear.rotation = -20
        linear.exposure = -0.7
        linear.contrast = 30
        linear.temperature = 40

        var luma = MaskLayer(shape: .none, name: "luma")
        luma.lumaEnabled = true
        luma.lumaLow = 55
        luma.lumaHigh = 90
        luma.lumaSoftness = 15
        luma.saturation = -80
        luma.tint = 30
        luma.strength = 70

        var inverted = MaskLayer(shape: .radial, name: "inverted")
        inverted.invert = true
        inverted.radiusX = 0.25
        inverted.radiusY = 0.25
        inverted.feather = 20
        inverted.contrast = -30
        inverted.lumaEnabled = true
        inverted.lumaLow = 10
        inverted.lumaHigh = 60

        s.masks = [radial, linear, luma, inverted]
        s.basic.contrast = 10
        try checkParity("masks", s)
    }

    // MARK: Sources

    func testYCbCrSourceDecodes() throws {
        // Two planes as a video decoder delivers them: 10 bits in the top of 16.
        let r = try makeRenderer()
        let w = 64, h = 32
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
        let lumaTexture = try XCTUnwrap(r.device.makeTexture(width: w, height: h, format: .r16))
        let chromaTexture = try XCTUnwrap(r.device.makeTexture(width: w / 2, height: h / 2, format: .rg16))
        luma.withUnsafeBytes { lumaTexture.write($0, rowBytes: w * 2) }
        chroma.withUnsafeBytes { chromaTexture.write($0, rowBytes: (w / 2) * 4) }
        let rows = YCbCr.toRGBRows(matrix: .bt709, bitDepth: 10, containerBits: 16, fullRange: false)
        let source = FrameSource(pixels: .yuv(luma: lumaTexture, chroma: chromaTexture, rows: rows, chromaOffset: SIMD2(0, 0)),
                                 storedWidth: w, storedHeight: h)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        let out = Renderer.readPixels(try r.renderImage(source: source, options: options))
        for (i, bar) in testBars.enumerated() {
            let got = pixel(out, w, i * barWidth + barWidth / 2, h / 2)
            assertColor(got, saturate3(expectedRGB(forBar: bar)), accuracy: 0.004, "bar \(i)")
        }
    }

    func testOrientation() throws {
        let r = try makeRenderer()
        // 4×2 source with a distinct colour in each corner.
        let w = 4, h = 2
        var px = solidPixels(width: w, height: h, Vec3(0.5, 0.5, 0.5))
        func set(_ x: Int, _ y: Int, _ c: Vec3) {
            let i = (y * w + x) * 4
            px[i] = c.x
            px[i + 1] = c.y
            px[i + 2] = c.z
        }
        let tl = Vec3(1, 0, 0), tr = Vec3(0, 1, 0), bl = Vec3(0, 0, 1), br = Vec3(1, 1, 0)
        set(0, 0, tl)
        set(3, 0, tr)
        set(0, 1, bl)
        set(3, 1, br)
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0

        // (turns, expected display corners: top-left, top-right, bottom-left, bottom-right)
        let cases: [(Int, Vec3, Vec3, Vec3, Vec3)] = [
            (0, tl, tr, bl, br),
            (1, bl, tl, br, tr),
            (2, br, bl, tr, tl),
            (3, tr, br, tl, bl),
        ]
        for (turns, eTL, eTR, eBL, eBR) in cases {
            let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h, quarterTurns: turns)
            let outTex = try r.renderImage(source: source, options: options)
            let dw = outTex.width, dh = outTex.height
            XCTAssertEqual(dw, turns % 2 == 1 ? h : w)
            XCTAssertEqual(dh, turns % 2 == 1 ? w : h)
            let out = Renderer.readPixels(outTex)
            assertColor(pixel(out, dw, 0, 0), eTL, accuracy: 0.01, "turns \(turns) top-left")
            assertColor(pixel(out, dw, dw - 1, 0), eTR, accuracy: 0.01, "turns \(turns) top-right")
            assertColor(pixel(out, dw, 0, dh - 1), eBL, accuracy: 0.01, "turns \(turns) bottom-left")
            assertColor(pixel(out, dw, dw - 1, dh - 1), eBR, accuracy: 0.01, "turns \(turns) bottom-right")
        }
    }

    func testViewTransformPlacesPictureAndBackground() throws {
        let r = try makeRenderer()
        let texture = try r.makeSourceTexture(width: 8, height: 8, rgba: solidPixels(width: 8, height: 8, Vec3(0.8, 0.4, 0.2)))
        let source = FrameSource(pixels: .rgb(texture), storedWidth: 8, storedHeight: 8)
        let target = try r.makeOutputTexture(width: 64, height: 32)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        options.background = 0.25
        let view = ViewTransform.fit(imageWidth: 8, imageHeight: 8, targetWidth: 64, targetHeight: 32)
        XCTAssertEqual(view.scale, 4, accuracy: 1e-9)
        XCTAssertEqual(view.originX, 16, accuracy: 1e-9)
        try r.encode(source: source, options: options, view: view, target: target)
        let out = Renderer.readPixels(target)
        assertColor(pixel(out, 64, 32, 16), Vec3(0.8, 0.4, 0.2), accuracy: 0.003, "centre")
        assertColor(pixel(out, 64, 17, 1), Vec3(0.8, 0.4, 0.2), accuracy: 0.003, "inside edge")
        assertColor(pixel(out, 64, 4, 16), Vec3(repeating: 0.25), accuracy: 0.003, "left margin")
        assertColor(pixel(out, 64, 60, 16), Vec3(repeating: 0.25), accuracy: 0.003, "right margin")
    }

    func testDownscalingAverages() throws {
        // A one-pixel checkerboard shown at quarter size must come out mid grey,
        // not alias to black or white.
        let r = try makeRenderer()
        let w = 64, h = 64
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v: Float = (x + y) % 2 == 0 ? 0.2 : 0.8
                let i = (y * w + x) * 4
                px[i] = v
                px[i + 1] = v
                px[i + 2] = v
            }
        }
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h)
        let target = try r.makeOutputTexture(width: 16, height: 16)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        try r.encode(source: source, options: options,
                     view: ViewTransform(scale: 0.25, originX: 0, originY: 0), target: target)
        let out = Renderer.readPixels(target)
        for (x, y) in [(3, 3), (8, 8), (12, 5)] {
            XCTAssertEqual(pixel(out, 16, x, y).x, 0.5, accuracy: 0.02, "pixel (\(x),\(y))")
        }
    }

    // MARK: Lens

    /// A picture in which every pixel's red and green say where it is.
    func positionPixels(width: Int, height: Int) -> [Float] {
        var px = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                px[i] = (Float(x) + 0.5) / Float(width)
                px[i + 1] = (Float(y) + 0.5) / Float(height)
                px[i + 2] = 0.5
            }
        }
        return px
    }

    /// The shader and `LensMap` must agree on where every point comes from, for every lens
    /// and whichever way up the footage is.
    func testLensLookupMatchesTheMap() throws {
        let r = try makeRenderer()
        let w = 512, h = 288
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: positionPixels(width: w, height: h))
        for mode in [LensMode.wide, .superView, .hyperView] {
            var options = FrameOptions(settings: GradeSettings())
            options.ditherAmplitude = 0
            options.settings.lens = LensSettings(mode: mode)
            options.settings.lens.amount = mode == .superView ? 70 : 100
            let map = try XCTUnwrap(LensMap(options.settings.lens, aspect: Double(w) / Double(h)))
            for turns in 0..<4 {
                let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h, quarterTurns: turns)
                let outTexture = try r.renderImage(source: source, options: options)
                let dw = outTexture.width, dh = outTexture.height
                let out = Renderer.readPixels(outTexture)
                var worst: Float = 0
                var info = ""
                for y in stride(from: 0, to: dh, by: 3) {
                    for x in stride(from: 0, to: dw, by: 3) {
                        let u = (Float(x) + 0.5) / Float(dw), v = (Float(y) + 0.5) / Float(dh)
                        let stored = [Vec2(u, v), Vec2(v, 1 - u), Vec2(1 - u, 1 - v), Vec2(1 - v, u)][turns]
                        let expected = map.source(at: stored)
                        let got = pixel(out, dw, x, y)
                        let e = max(abs(got.x - expected.x), abs(got.y - expected.y))
                        if e > worst || e.isNaN {
                            worst = e.isNaN ? .infinity : e
                            info = "at (\(x), \(y)): expected \(expected), got \(got)"
                        }
                    }
                }
                XCTAssertLessThan(worst, 0.003, "\(mode), \(turns) turns \(info)")
            }
        }
    }

    func testLensIsLeftOutOfTheOriginalAndFollowsItsSettings() throws {
        let r = try makeRenderer()
        let w = 128, h = 72
        let px = positionPixels(width: w, height: h)
        let plain = try render(r, px, w, h) { _ in }
        let original = try render(r, px, w, h) {
            $0.settings.lens = LensSettings(mode: .wide)
            $0.bypass = true
        }
        let straight = try render(r, px, w, h) { $0.settings.lens = LensSettings(mode: .wide) }
        let zoomed = try render(r, px, w, h) {
            $0.settings.lens = LensSettings(mode: .wide)
            $0.settings.lens.zoom = 50
        }
        let off = try render(r, px, w, h) { _ in }
        // Straightened, the right edge shows a point some way in from the recorded edge;
        // zoomed in, one further in still.
        let edge = { (image: [Float]) in pixel(image, w, w - 1, h / 2).x }
        XCTAssertEqual(edge(original), edge(plain), accuracy: 0.002, "the original keeps its bend")
        XCTAssertLessThan(edge(straight), edge(plain) - 0.05)
        XCTAssertLessThan(edge(zoomed), edge(straight) - 0.05, "a new setting is taken up")
        XCTAssertEqual(off, plain, "switched off again, nothing is left of it")
        assertColor(pixel(straight, w, w / 2, h / 2), pixel(plain, w, w / 2, h / 2), accuracy: 0.003, "the centre stays put")
    }

    func testLensIsAppliedToTheEffectsBuffersToo() throws {
        // The blurred copy must show the same straightened picture as the sharp one. On a
        // smooth ramp blurring changes nothing, so any difference is a shift between them.
        let r = try makeRenderer()
        let w = 256, h = 144
        let px = positionPixels(width: w, height: h)
        let sharp = try render(r, px, w, h) { $0.settings.lens = LensSettings(mode: .superView) }
        let blurred = try render(r, px, w, h) {
            $0.settings.lens = LensSettings(mode: .superView)
            $0.settings.blurVignette.amount = 60
            $0.settings.blurVignette.size = 0
            $0.settings.blurVignette.feather = 0
        }
        for (x, y) in [(60, 40), (200, 40), (60, 110), (210, 100)] {
            assertColor(pixel(blurred, w, x, y), pixel(sharp, w, x, y), accuracy: 0.01, "(\(x), \(y))")
        }
    }

    // MARK: Effects

    func render(_ r: Renderer, _ pixels: [Float], _ w: Int, _ h: Int, _ configure: (inout FrameOptions) -> Void) throws -> [Float] {
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: pixels)
        let source = FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        configure(&options)
        return Renderer.readPixels(try r.renderImage(source: source, options: options))
    }

    func testVignette() throws {
        let r = try makeRenderer()
        let w = 96, h = 54
        let grey = solidPixels(width: w, height: h, Vec3(repeating: 0.6))
        let dark = try render(r, grey, w, h) { $0.settings.vignette.amount = 80 }
        XCTAssertEqual(pixel(dark, w, w / 2, h / 2).x, 0.6, accuracy: 0.003, "centre untouched")
        XCTAssertLessThan(pixel(dark, w, 1, 1).x, 0.35, "corner darkened")
        XCTAssertLessThan(pixel(dark, w, w - 2, h - 2).x, 0.35)
        let light = try render(r, grey, w, h) { $0.settings.vignette.amount = -80 }
        XCTAssertGreaterThan(pixel(light, w, 1, 1).x, 0.7, "negative vignette lightens")
    }

    func testGlow() throws {
        let r = try makeRenderer()
        let w = 192, h = 108
        var px = solidPixels(width: w, height: h, Vec3(repeating: 0.08))
        for y in (h / 2 - 6)..<(h / 2 + 6) {
            for x in (w / 2 - 6)..<(w / 2 + 6) {
                let i = (y * w + x) * 4
                px[i] = 1
                px[i + 1] = 0.95
                px[i + 2] = 0.9
            }
        }
        let plain = try render(r, px, w, h) { _ in }
        let glow = try render(r, px, w, h) {
            $0.settings.glow.amount = 100
            $0.settings.glow.threshold = 50
            $0.settings.glow.radius = 40
        }
        func at(_ image: [Float], _ dx: Int) -> Float { pixel(image, w, w / 2 + dx, h / 2).x }
        // Just outside the bright square the glow spills over…
        XCTAssertGreaterThan(at(glow, 14), at(plain, 14) + 0.02, "glow spreads past the highlight")
        // …fades steadily with distance…
        var previous = at(glow, 8)
        for dx in [14, 20, 30, 50, 90] {
            XCTAssertLessThanOrEqual(at(glow, dx), previous + 0.0005, "glow fades with distance (dx \(dx))")
            previous = at(glow, dx)
        }
        // …and never darkens anything.
        XCTAssertGreaterThanOrEqual(pixel(glow, w, 4, 4).x, pixel(plain, w, 4, 4).x - 0.003)
        XCTAssertGreaterThanOrEqual(at(glow, 0), 0.99)
        // A wider radius carries the light further. This also proves the deep levels of
        // the highlight pyramid still hold the highlight's energy.
        let wide = try render(r, px, w, h) {
            $0.settings.glow.amount = 100
            $0.settings.glow.threshold = 50
            $0.settings.glow.radius = 100
        }
        XCTAssertGreaterThan(at(wide, 50), at(glow, 50) + 0.001)
        XCTAssertGreaterThan(at(wide, 50), at(plain, 50) + 0.0015)
    }

    /// On a flat picture every level of the highlight pyramid holds the same value, so
    /// the glow must not depend on its radius. A pyramid with empty levels fails this.
    func testGlowOnFlatPictureIsIndependentOfRadius() throws {
        let r = try makeRenderer()
        let w = 192, h = 108
        let grey = solidPixels(width: w, height: h, Vec3(repeating: 0.8))
        var results: [Float] = []
        for radius in [0.0, 40.0, 100.0] {
            let out = try render(r, grey, w, h) {
                $0.settings.glow.amount = 50
                $0.settings.glow.threshold = 20
                $0.settings.glow.radius = radius
            }
            results.append(pixel(out, w, w / 2, h / 2).x)
        }
        // Screen of 0.8 with 0.5 × 0.8 of glow.
        let expected: Float = 1 - (1 - 0.8) * (1 - 0.4)
        for v in results {
            XCTAssertEqual(v, expected, accuracy: 0.01, "glow at radii 0/40/100: \(results)")
        }
    }

    func testBlurVignette() throws {
        let r = try makeRenderer()
        let w = 256, h = 144
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v: Float = ((x / 2) + (y / 2)) % 2 == 0 ? 0.2 : 0.8
                let i = (y * w + x) * 4
                px[i] = v
                px[i + 1] = v
                px[i + 2] = v
            }
        }
        let out = try render(r, px, w, h) {
            $0.settings.blurVignette.amount = 100
            $0.settings.blurVignette.size = 60
            $0.settings.blurVignette.feather = 20
        }
        func contrast(_ cx: Int, _ cy: Int) -> Float {
            var lo: Float = 1, hi: Float = 0
            for y in (cy - 3)...(cy + 3) {
                for x in (cx - 3)...(cx + 3) {
                    let v = pixel(out, w, x, y).x
                    lo = min(lo, v)
                    hi = max(hi, v)
                }
            }
            return hi - lo
        }
        XCTAssertGreaterThan(contrast(w / 2, h / 2), 0.55, "centre stays sharp")
        XCTAssertLessThan(contrast(6, 6), 0.15, "corner is blurred")
        XCTAssertEqual(pixel(out, w, 6, 6).x, 0.5, accuracy: 0.08, "blur keeps the average brightness")
    }

    func testGrainAndDither() throws {
        let r = try makeRenderer()
        let w = 96, h = 54
        let grey = solidPixels(width: w, height: h, Vec3(repeating: 0.5))
        let out = try render(r, grey, w, h) {
            $0.settings.grain.amount = 100
            $0.time = 0.1
        }
        var sum: Float = 0, sumSq: Float = 0
        for i in 0..<(w * h) {
            let v = out[i * 4]
            sum += v
            sumSq += (v - 0.5) * (v - 0.5)
        }
        let mean = sum / Float(w * h), sd = (sumSq / Float(w * h)).squareRoot()
        XCTAssertEqual(mean, 0.5, accuracy: 0.02, "grain does not shift brightness")
        XCTAssertGreaterThan(sd, 0.01, "grain is visible")
        XCTAssertLessThan(sd, 0.1)

        // Dither alone is tiny and unbiased.
        let dithered = try render(r, grey, w, h) { $0.ditherAmplitude = 1.0 / 255.0 }
        var dsum: Float = 0, dmax: Float = 0
        for i in 0..<(w * h) {
            dsum += dithered[i * 4]
            dmax = max(dmax, abs(dithered[i * 4] - 0.5))
        }
        XCTAssertEqual(dsum / Float(w * h), 0.5, accuracy: 0.002)
        XCTAssertLessThan(dmax, 0.006)
        XCTAssertGreaterThan(dmax, 0.0005)
    }

    func testBypassAndMaskOverlay() throws {
        let r = try makeRenderer()
        let w = 32, h = 32
        let grey = solidPixels(width: w, height: h, Vec3(repeating: 0.4))
        let bypassed = try render(r, grey, w, h) {
            $0.settings.basic.exposure = 2
            $0.settings.vignette.amount = 100
            $0.bypass = true
        }
        XCTAssertEqual(pixel(bypassed, w, 1, 1).x, 0.4, accuracy: 0.003)

        var mask = MaskLayer(shape: .radial, name: "m")
        mask.radiusX = 0.2
        mask.radiusY = 0.2
        mask.feather = 10
        let overlay = try render(r, grey, w, h) {
            $0.settings.masks = [mask]
            $0.overlayMask = mask.id
        }
        let inside = pixel(overlay, w, w / 2, h / 2), outside = pixel(overlay, w, 1, 1)
        XCTAssertGreaterThan(inside.x - inside.y, 0.2, "mask area is tinted red")
        assertColor(outside, Vec3(repeating: 0.4), accuracy: 0.003, "outside the mask")
        // Without the overlay the unadjusted mask is invisible.
        let hidden = try render(r, grey, w, h) { $0.settings.masks = [mask] }
        assertColor(pixel(hidden, w, w / 2, h / 2), Vec3(repeating: 0.4), accuracy: 0.003, "no overlay")
    }

    func testHistogramIsDelivered() throws {
        let r = try makeRenderer()
        let w = 64, h = 36
        let got = expectation(description: "histogram")
        var result = Histogram.empty
        r.onHistogram = { histogram in
            result = histogram
            got.fulfill()
        }
        _ = try render(r, solidPixels(width: w, height: h, Vec3(0.25, 0.5, 0.75)), w, h) { $0.wantsHistogram = true }
        wait(for: [got], timeout: 10)
        func peak(_ bins: [Float]) -> Int { bins.indices.max(by: { bins[$0] < bins[$1] }) ?? -1 }
        XCTAssertEqual(peak(result.red), 64, accuracy: 1)
        XCTAssertEqual(peak(result.green), 128, accuracy: 1)
        XCTAssertEqual(peak(result.blue), 191, accuracy: 1)
    }
}
