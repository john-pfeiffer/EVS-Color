import XCTest
@testable import EVSColorCore

final class PipelineTests: XCTestCase {
    let ramp: [Float] = (0...100).map { Float($0) / 100 }

    func assertClose(_ a: Vec3, _ b: Vec3, _ accuracy: Float, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, message, file: file, line: line)
    }

    func testDefaultGradeIsANoOp() {
        let p = ReferencePipeline(settings: GradeSettings())
        for r in stride(from: Float(0), through: 1, by: 0.125) {
            for g in stride(from: Float(0), through: 1, by: 0.125) {
                for b in stride(from: Float(0), through: 1, by: 0.125) {
                    let c = Vec3(r, g, b)
                    assertClose(p.grade(c), c, 2e-5, "default grade changed \(c)")
                }
            }
        }
    }

    func testUniformLayout() {
        XCTAssertEqual(MemoryLayout<Vec4>.stride, 16)
        XCTAssertEqual(GradeUniforms().values.count, GradeUniforms.slotCount)
        let src = GradeUniforms.metalStructSource
        for slot in UniformSlot.allCases {
            XCTAssertTrue(src.contains("float4 \(slot);"), "missing \(slot)")
        }
        XCTAssertTrue(src.contains("MaskU masks[8];"))
        XCTAssertTrue(src.contains("float4 mixer[12];"))
        XCTAssertEqual(GradeUniforms.slotCount, UniformSlot.allCases.count + 8 * 5 + 12)
        var u = GradeUniforms()
        u.mixer = (0..<12).map { Vec4(repeating: Float($0)) }
        XCTAssertEqual(u.values.suffix(12).map(\.x), (0..<12).map(Float.init), "the mixer's table is the end of the block")
        XCTAssertEqual(u.mask(7, 4), Vec4(repeating: 0))
    }

    func testExposureIsStopsInLinearLight() {
        var s = GradeSettings()
        s.basic.exposure = -1
        let p = ReferencePipeline(settings: s)
        let o = p.grade(Vec3(repeating: 0.5))
        // One stop down in linear light, through a 2.2 gamma.
        XCTAssertEqual(o.x, 0.5 * powf(0.5, 1 / 2.2), accuracy: 1e-4)
    }

    func testPositiveExposureRollsOffInsteadOfClipping() {
        var s = GradeSettings()
        s.basic.exposure = 1.5
        let p = ReferencePipeline(settings: s)
        var prev: Float = -1
        var distinctHighlights = Set<Int>()
        for v in ramp {
            let o = p.grade(Vec3(repeating: v)).x
            XCTAssertGreaterThanOrEqual(o, prev - 1e-6)
            XCTAssertLessThanOrEqual(o, 1.0001)
            prev = o
            if v > 0.7 { distinctHighlights.insert(Int(o * 10000)) }
        }
        // The top of the range is still separated rather than flattened to white.
        XCTAssertGreaterThan(distinctHighlights.count, 20)
        XCTAssertEqual(p.grade(Vec3(repeating: 1)).x, 1, accuracy: 0.002)
    }

    func testEveryToneSliderIsMonotonic() {
        let paths: [(String, WritableKeyPath<BasicSettings, Double>)] = [
            ("contrast", \.contrast), ("highlights", \.highlights), ("shadows", \.shadows),
            ("whites", \.whites), ("blacks", \.blacks),
        ]
        for (name, path) in paths {
            for value in [-100.0, -50, 50, 100] {
                var s = GradeSettings()
                s.basic[keyPath: path] = value
                let p = ReferencePipeline(settings: s)
                var prev: Float = -1
                for v in ramp {
                    let o = p.grade(Vec3(repeating: v)).x
                    XCTAssertGreaterThanOrEqual(o, prev - 1e-5, "\(name)=\(value) reverses at \(v)")
                    XCTAssertTrue(o >= 0 && o <= 1)
                    prev = o
                }
            }
        }
    }

    func testToneSliderDirections() {
        func out(_ path: WritableKeyPath<BasicSettings, Double>, _ value: Double, at v: Float) -> Float {
            var s = GradeSettings()
            s.basic[keyPath: path] = value
            return ReferencePipeline(settings: s).grade(Vec3(repeating: v)).x
        }
        XCTAssertGreaterThan(out(\.shadows, 60, at: 0.15), 0.15)
        XCTAssertEqual(out(\.shadows, 60, at: 0.9), 0.9, accuracy: 0.01)
        XCTAssertLessThan(out(\.highlights, -60, at: 0.85), 0.85)
        XCTAssertEqual(out(\.highlights, -60, at: 0.1), 0.1, accuracy: 0.01)
        XCTAssertEqual(out(\.highlights, -100, at: 1.0), 1.0, accuracy: 1e-4)
        XCTAssertLessThan(out(\.blacks, -60, at: 0.05), 0.05)
        XCTAssertGreaterThan(out(\.whites, 60, at: 0.9), 0.9)
        XCTAssertGreaterThan(out(\.contrast, 60, at: 0.8), 0.8)
        XCTAssertLessThan(out(\.contrast, 60, at: 0.2), 0.2)
        XCTAssertEqual(out(\.contrast, 60, at: GradeUniforms.contrastPivot), GradeUniforms.contrastPivot, accuracy: 1e-4)
    }

    func testSaturation() {
        var s = GradeSettings()
        s.basic.saturation = -100
        let grey = ReferencePipeline(settings: s).grade(Vec3(0.8, 0.3, 0.2))
        XCTAssertEqual(grey.x, grey.y, accuracy: 1e-5)
        XCTAssertEqual(grey.y, grey.z, accuracy: 1e-5)
        s.basic.saturation = 50
        let vivid = ReferencePipeline(settings: s).grade(Vec3(0.6, 0.4, 0.3))
        XCTAssertGreaterThan(vivid.x - vivid.z, 0.3)
        // Vibrance moves muted colours more than saturated ones.
        var v = GradeSettings()
        v.basic.vibrance = 100
        let p = ReferencePipeline(settings: v)
        let muted = p.grade(Vec3(0.55, 0.5, 0.45)), strong = p.grade(Vec3(0.9, 0.5, 0.1))
        XCTAssertGreaterThan((muted.x - muted.z) / 0.1, (strong.x - strong.z) / 0.8)
    }

    func testWheelsTintTheirRange() {
        var s = GradeSettings()
        s.wheels.shadows = ColorWheel(x: 1, y: 0) // red
        var p = ReferencePipeline(settings: s)
        let dark = p.grade(Vec3(repeating: 0.1)), bright = p.grade(Vec3(repeating: 0.95))
        XCTAssertGreaterThan(dark.x - dark.y, 0.05)
        XCTAssertLessThan(abs(bright.x - bright.y), 0.03)

        s = GradeSettings()
        s.wheels.highlights = ColorWheel(x: -0.5, y: 0.866) // green
        p = ReferencePipeline(settings: s)
        let hi = p.grade(Vec3(repeating: 0.7)), lo = p.grade(Vec3(repeating: 0.02))
        XCTAssertGreaterThan(hi.y - hi.x, 0.05)
        XCTAssertLessThan(abs(lo.y - lo.x), 0.02)

        s = GradeSettings()
        s.wheels.midtones.level = 50
        p = ReferencePipeline(settings: s)
        XCTAssertGreaterThan(p.grade(Vec3(repeating: 0.5)).x, 0.55)
        XCTAssertEqual(p.grade(Vec3(repeating: 0)).x, 0, accuracy: 1e-5)
        XCTAssertEqual(p.grade(Vec3(repeating: 1)).x, 1, accuracy: 1e-5)
    }

    // MARK: Log footage

    func testFLogBuiltInConversion() {
        var s = GradeSettings()
        s.input.profile = .fLog
        let p = ReferencePipeline(settings: s)
        // 18% grey (F-Log code 0.459) should land near display mid grey.
        let grey = p.grade(Vec3(repeating: LogCurves.encode(0.18, .fLog)))
        XCTAssertEqual(grey.x, 0.44, accuracy: 0.03)
        XCTAssertEqual(grey.x, grey.y, accuracy: 1e-4)
        XCTAssertEqual(grey.y, grey.z, accuracy: 1e-4)
        // Monotonic across the whole code range, black to white.
        var prev: Float = -1
        for v in ramp {
            let o = p.grade(Vec3(repeating: v)).x
            XCTAssertGreaterThanOrEqual(o, prev - 1e-5)
            prev = o
        }
        XCTAssertLessThan(p.grade(Vec3(repeating: 0.0929)).x, 0.02)
        XCTAssertEqual(p.grade(Vec3(repeating: 1)).x, 1, accuracy: 0.005)
    }

    func testFLogGamutIsConvertedToRec709() {
        var s = GradeSettings()
        s.input.profile = .fLog
        // A Rec.709 red expressed in F-Gamut (Rec.2020), then F-Log encoded.
        let red709 = Vec3(0.3, 0.02, 0.02)
        let in2020 = ColorMath.convert(from: .rec709, to: .rec2020).apply(red709)
        let encoded = LogCurves.encode(in2020, .fLog)
        let withGamut = ReferencePipeline(settings: s).grade(encoded)
        s.input.gamut = .rec709
        let without = ReferencePipeline(settings: s).grade(encoded)
        // Treating F-Gamut data as Rec.709 gives a visibly duller red.
        XCTAssertGreaterThan(withGamut.x - withGamut.y, (without.x - without.y) + 0.03)
    }

    func testTechnicalLUTReceivesLogValues() {
        // A LUT that decodes F-Log itself must see untouched code values at 0 exposure.
        var s = GradeSettings()
        s.input.profile = .fLog
        s.input.conversion = .lut
        s.input.conversionLUT = "probe"
        let passThrough = CubeLUT.identity(size: 33)
        var p = ReferencePipeline(settings: s, techLUT: passThrough)
        for v in [Float(0.12), 0.3, 0.459, 0.7, 0.95] {
            XCTAssertEqual(p.grade(Vec3(repeating: v)).x, v, accuracy: 0.0008, "log value \(v) altered")
        }
        // Exposure is applied in linear light underneath the LUT: +1 stop on 18% grey
        // must come out as the F-Log code for 36%.
        s.basic.exposure = 1
        p = ReferencePipeline(settings: s, techLUT: passThrough)
        let o = p.grade(Vec3(repeating: LogCurves.encode(0.18, .fLog))).x
        XCTAssertEqual(o, LogCurves.encode(0.36, .fLog), accuracy: 0.001)
    }

    func testMissingConversionLUTFallsBackToBuiltIn() {
        var s = GradeSettings()
        s.input.profile = .fLog
        s.input.conversion = .lut
        let noLUT = ReferencePipeline(settings: s)
        s.input.conversion = .builtIn
        let builtIn = ReferencePipeline(settings: s)
        assertClose(noLUT.grade(Vec3(0.4, 0.5, 0.6)), builtIn.grade(Vec3(0.4, 0.5, 0.6)), 1e-6)
    }

    func testGoProProfilesProduceSensiblePictures() {
        for profile in [InputProfile.gpLog, .goProFlat] {
            var s = GradeSettings()
            s.input.profile = profile
            let p = ReferencePipeline(settings: s)
            var prev: Float = -1
            for v in ramp {
                let o = p.grade(Vec3(repeating: v)).x
                XCTAssertGreaterThanOrEqual(o, prev - 1e-5)
                prev = o
            }
            XCTAssertEqual(p.grade(Vec3(repeating: 0)).x, 0, accuracy: 1e-4)
            XCTAssertEqual(p.grade(Vec3(repeating: 1)).x, 1, accuracy: 0.005)
        }
    }

    func testLookLUTIntensity() {
        var s = GradeSettings()
        s.look.lut = "invert"
        let invert = CubeLUT.generate(size: 17) { Vec3(repeating: 1) - $0 }
        let c = Vec3(0.2, 0.5, 0.9)
        s.look.intensity = 100
        assertClose(ReferencePipeline(settings: s, lookLUT: invert).grade(c), Vec3(0.8, 0.5, 0.1), 1e-4)
        s.look.intensity = 50
        assertClose(ReferencePipeline(settings: s, lookLUT: invert).grade(c), Vec3(0.5, 0.5, 0.5), 1e-4)
        s.look.intensity = 0
        assertClose(ReferencePipeline(settings: s, lookLUT: invert).grade(c), c, 1e-4)
        // A look that is named but not loaded leaves the picture alone.
        s.look.intensity = 100
        assertClose(ReferencePipeline(settings: s).grade(c), c, 1e-4)
    }

    // MARK: Masks

    func testRadialMask() {
        var s = GradeSettings()
        var m = MaskLayer(shape: .radial, name: "Spot")
        m.centerX = 0.25
        m.centerY = 0.5
        m.radiusX = 0.2
        m.radiusY = 0.2
        m.feather = 50
        m.exposure = 1
        s.masks = [m]
        let p = ReferencePipeline(settings: s, aspect: 2.0)
        let c = Vec3(repeating: 0.4)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.25, 0.5), color: c), 1, accuracy: 1e-6)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.75, 0.5), color: c), 0, accuracy: 1e-6)
        // Radii are in image heights, so on a 2:1 frame 0.2 high is 0.1 wide in uv.
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.25 + 0.1001, 0.5), color: c), 0, accuracy: 0.01)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.25, 0.5 + 0.2001), color: c), 0, accuracy: 0.01)
        let half = p.maskCoverage(0, uv: Vec2(0.25, 0.5 + 0.15), color: c)
        XCTAssertEqual(half, 0.5, accuracy: 0.01)
        XCTAssertGreaterThan(p.grade(c, uv: Vec2(0.25, 0.5)).x, 0.5)
        XCTAssertEqual(p.grade(c, uv: Vec2(0.9, 0.9)).x, 0.4, accuracy: 1e-5)

        s.masks[0].invert = true
        let inv = ReferencePipeline(settings: s, aspect: 2.0)
        XCTAssertEqual(inv.maskCoverage(0, uv: Vec2(0.25, 0.5), color: c), 0, accuracy: 1e-6)
        XCTAssertEqual(inv.maskCoverage(0, uv: Vec2(0.9, 0.9), color: c), 1, accuracy: 1e-6)
    }

    func testRotatedEllipseMask() {
        var s = GradeSettings()
        var m = MaskLayer(shape: .radial, name: "Ellipse")
        m.radiusX = 0.4
        m.radiusY = 0.1
        m.feather = 1
        m.rotation = 90
        m.exposure = 1
        s.masks = [m]
        let p = ReferencePipeline(settings: s, aspect: 1.0)
        let c = Vec3(repeating: 0.4)
        // Rotated a quarter turn, the long axis is now vertical.
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5, 0.5 + 0.3), color: c), 1, accuracy: 1e-4)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5 + 0.3, 0.5), color: c), 0, accuracy: 1e-4)
    }

    func testLinearMask() {
        var s = GradeSettings()
        var m = MaskLayer(shape: .linear, name: "Sky")
        m.centerY = 0.4
        m.radiusX = 0.2
        m.exposure = -1
        s.masks = [m]
        let p = ReferencePipeline(settings: s)
        let c = Vec3(repeating: 0.6)
        // Full strength above the line, none below, half on it.
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.3, 0.1), color: c), 1, accuracy: 1e-6)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.7, 0.9), color: c), 0, accuracy: 1e-6)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5, 0.4), color: c), 0.5, accuracy: 1e-6)
        XCTAssertLessThan(p.grade(c, uv: Vec2(0.5, 0.05)).x, 0.5)
    }

    func testLuminanceRangeMask() {
        var s = GradeSettings()
        var m = MaskLayer(shape: .none, name: "Highlights")
        m.lumaEnabled = true
        m.lumaLow = 70
        m.lumaHigh = 100
        m.lumaSoftness = 10
        m.saturation = -100
        s.masks = [m]
        let p = ReferencePipeline(settings: s)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5, 0.5), color: Vec3(repeating: 0.9)), 1, accuracy: 1e-6)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5, 0.5), color: Vec3(repeating: 0.3)), 0, accuracy: 1e-6)
        XCTAssertEqual(p.maskCoverage(0, uv: Vec2(0.5, 0.5), color: Vec3(repeating: 1.0)), 1, accuracy: 1e-6)
        let bright = p.grade(Vec3(0.95, 0.85, 0.7))
        XCTAssertEqual(bright.x, bright.z, accuracy: 1e-4)
        let dark = p.grade(Vec3(0.3, 0.2, 0.1))
        XCTAssertEqual(dark.x - dark.z, 0.2, accuracy: 1e-4)
    }

    func testDisabledAndEmptyMasksAreSkipped() {
        var s = GradeSettings()
        var a = MaskLayer(shape: .radial, name: "Off")
        a.exposure = 2
        a.enabled = false
        let b = MaskLayer(shape: .radial, name: "No adjustment")
        s.masks = [a, b]
        let u = GradeUniforms.make(settings: s, context: GradeContext())
        XCTAssertEqual(u[.basicB].w, 0)
    }

    func testOverlayMaskIsPackedEvenWithoutAdjustments() {
        var s = GradeSettings()
        var a = MaskLayer(shape: .radial, name: "Graded")
        a.exposure = 1
        let b = MaskLayer(shape: .linear, name: "Being drawn")
        s.masks = [a, b]
        let u = GradeUniforms.make(settings: s, context: GradeContext(), overlayMask: b.id)
        XCTAssertEqual(u[.basicB].w, 2)
        XCTAssertEqual(u[.frameA].w, 1)
        // A mask with no adjustment leaves the picture untouched.
        let p = ReferencePipeline(uniforms: u)
        let plain = ReferencePipeline(uniforms: GradeUniforms.make(settings: s, context: GradeContext()))
        let c = Vec3(0.3, 0.5, 0.7)
        assertClose(p.grade(c, uv: Vec2(0.9, 0.05)), plain.grade(c, uv: Vec2(0.9, 0.05)), 1e-6)
        XCTAssertEqual(GradeUniforms.make(settings: s, context: GradeContext())[.frameA].w, -1)
    }

    func testMaskCountIsCapped() {
        var s = GradeSettings()
        for i in 0..<12 {
            var m = MaskLayer(shape: .radial, name: "M\(i)")
            m.exposure = 0.1
            s.masks.append(m)
        }
        let u = GradeUniforms.make(settings: s, context: GradeContext())
        XCTAssertEqual(u[.basicB].w, Float(GradeSettings.maxMasks))
    }

    // MARK: Model

    func testSettingsCodableRoundTrip() throws {
        var s = GradeSettings()
        s.input.profile = .fLog
        s.input.conversion = .lut
        s.input.conversionLUT = "XT4_FLog_to_709"
        s.basic.exposure = 0.7
        s.wheels.midtones = ColorWheel(x: 0.1, y: -0.2, level: 5)
        s.look.lut = "Teal"
        s.glow.amount = 30
        var m = MaskLayer(shape: .linear, name: "Sky")
        m.exposure = -0.5
        s.masks = [m]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(GradeSettings.self, from: data)
        XCTAssertEqual(back, s)
    }

    func testSettingsDecodeLeniently() throws {
        // Old or partial files: missing sections and unknown keys must not fail.
        let json = #"{"basic":{"exposure":1.5,"futureSlider":3},"somethingNew":true,"masks":[{"shape":"linear"}]}"#
        let s = try JSONDecoder().decode(GradeSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.basic.exposure, 1.5)
        XCTAssertEqual(s.basic.contrast, 0)
        XCTAssertEqual(s.input.profile, .standard)
        XCTAssertEqual(s.masks.count, 1)
        XCTAssertEqual(s.masks[0].shape, .linear)
        XCTAssertEqual(s.masks[0].feather, 50)
        XCTAssertEqual(try JSONDecoder().decode(GradeSettings.self, from: Data("{}".utf8)), GradeSettings())
    }
}
