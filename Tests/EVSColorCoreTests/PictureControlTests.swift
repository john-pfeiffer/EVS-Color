import XCTest
@testable import EVSColorCore

final class PictureControlTests: XCTestCase {
    private func grey(_ v: Float) -> Vec3 {
        Vec3(repeating: v)
    }

    func testTheToneCurveRisesSmoothlyFromBlackToWhite() {
        XCTAssertEqual(NikonTone.curve(0), 0)
        XCTAssertEqual(NikonTone.curve(-1), 0)
        XCTAssertEqual(NikonTone.curve(1), 1)
        XCTAssertEqual(NikonTone.curve(4), 1)
        var previous = 0.0
        var steepest = 0.0
        var stop = -14.0
        while stop <= 0 {
            let v = NikonTone.curve(pow(2, stop))
            XCTAssertGreaterThanOrEqual(v, previous, "at \(stop) stops")
            steepest = max(steepest, v - previous)
            previous = v
            stop += 0.01
        }
        // No jump anywhere: a hundredth of a stop never moves the picture by a level.
        XCTAssertLessThan(steepest, 1.0 / 255)
        // It passes through its knots.
        for (i, knot) in NikonTone.knots.enumerated() {
            XCTAssertEqual(NikonTone.curve(pow(2, NikonTone.firstStop + Double(i) / 2)), knot, accuracy: 1e-9)
        }
    }

    func testStandardPutsMidGreyWhereTheCameraDoes() {
        // Measured on the camera's own pictures: mid grey comes out near level 116 of 255.
        let mid = PictureControl.standard.render(grey(0.18))
        XCTAssertEqual(mid.x * 255, 116, accuracy: 4)
        XCTAssertEqual(mid.x, mid.y)
        XCTAssertEqual(mid.y, mid.z)
        XCTAssertEqual(PictureControl.standard.render(grey(0)), grey(0))
        XCTAssertEqual(PictureControl.standard.render(grey(RawDevelop.sceneWhite)), grey(1))
        XCTAssertEqual(PictureControl.standard.render(grey(50)), grey(1))
    }

    func testEveryControlKeepsGreyGreyAndEndsAtBlackAndWhite() {
        for control in PictureControl.allCases {
            XCTAssertEqual(control.render(grey(0)), grey(0), "\(control)")
            XCTAssertEqual(control.render(grey(RawDevelop.sceneWhite)), grey(1), "\(control)")
            for level: Float in [0.01, 0.05, 0.18, 0.5, 1.2] {
                let c = control.render(grey(level))
                XCTAssertEqual(c.x, c.y, accuracy: 1e-5, "\(control) at \(level)")
                XCTAssertEqual(c.y, c.z, accuracy: 1e-5, "\(control) at \(level)")
                XCTAssertGreaterThan(c.y, 0)
                XCTAssertLessThan(c.y, 1)
            }
        }
    }

    func testTheControlsDifferAsNikonDescribesThem() {
        func spread(_ c: Vec3) -> Float {
            max(c.x, c.y, c.z) - min(c.x, c.y, c.z)
        }
        let orange = Vec3(0.40, 0.18, 0.06)
        let standard = spread(PictureControl.standard.render(orange))
        XCTAssertGreaterThan(spread(PictureControl.vivid.render(orange)), standard * 1.15)
        XCTAssertLessThan(spread(PictureControl.neutral.render(orange)), standard * 0.95)
        XCTAssertGreaterThan(spread(PictureControl.landscape.render(orange)), standard)
        XCTAssertLessThan(spread(PictureControl.portrait.render(orange)), standard)
        // More contrast: shadows darker and highlights brighter than Standard's.
        XCTAssertLessThan(PictureControl.vivid.render(grey(0.03)).y, PictureControl.standard.render(grey(0.03)).y)
        XCTAssertGreaterThan(PictureControl.vivid.render(grey(0.9)).y, PictureControl.standard.render(grey(0.9)).y)
        XCTAssertGreaterThan(PictureControl.neutral.render(grey(0.03)).y, PictureControl.standard.render(grey(0.03)).y)
    }

    func testMonochromeIsGreyAndItsFiltersWorkAsOnFilm() {
        let sky = Vec3(0.10, 0.22, 0.55), skin = Vec3(0.50, 0.30, 0.20), leaf = Vec3(0.08, 0.30, 0.05)
        for control in PictureControl.allCases where control.isMonochrome {
            for colour in [sky, skin, leaf] {
                let c = control.render(colour)
                XCTAssertEqual(c.x, c.y)
                XCTAssertEqual(c.y, c.z)
            }
            // The filter changes colours, not greys.
            XCTAssertEqual(control.render(grey(0.18)).y, PictureControl.monochrome.render(grey(0.18)).y, accuracy: 1e-5)
        }
        // Each of yellow, orange and red darkens a blue sky more than the one before.
        let none = PictureControl.monochrome.render(sky).y
        let yellow = PictureControl.monochromeYellow.render(sky).y
        let orange = PictureControl.monochromeOrange.render(sky).y
        let red = PictureControl.monochromeRed.render(sky).y
        XCTAssertGreaterThan(none, yellow)
        XCTAssertGreaterThan(yellow, orange)
        XCTAssertGreaterThan(orange, red)
        // Green brightens leaves and darkens skin.
        XCTAssertGreaterThan(PictureControl.monochromeGreen.render(leaf).y, PictureControl.monochrome.render(leaf).y)
        XCTAssertLessThan(PictureControl.monochromeGreen.render(skin).y, PictureControl.monochrome.render(skin).y)
        XCTAssertFalse(PictureControl.standard.isMonochrome)
    }

    func testTheShaperCoversSixteenStopsAndGoesBack() {
        XCTAssertEqual(LogCurves.shaper(0), 0)
        XCTAssertEqual(LogCurves.shaper(-3), 0)
        XCTAssertEqual(LogCurves.shaper(14.98), 1, accuracy: 1e-4)
        // A full photosite is on a point of the conversion LUT.
        XCTAssertEqual(LogCurves.shaper(RawDevelop.sceneWhite) * Float(PictureControl.conversionLUTSize - 1), 53, accuracy: 1e-3)
        var stop: Float = -14
        while stop <= 4 {
            let x = powf(2, stop)
            XCTAssertEqual(LogCurves.shaperDecode(LogCurves.shaper(x)), x, accuracy: x * 0.002 + 1e-7)
            stop += 0.25
        }
    }

    func testTheConversionLUTGivesWhatTheControlGives() {
        var state: UInt64 = 7
        func random() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        for control in [PictureControl.standard, .vivid, .monochromeRed] {
            let lut = control.conversionLUT()
            XCTAssertEqual(lut.size, PictureControl.conversionLUTSize)
            var errors: [Float] = []
            for _ in 0..<4000 {
                // Colours over fourteen stops, most of them not grey.
                let level = powf(2, random() * 14 - 11)
                let scene = Vec3(level * (0.3 + random()), level * (0.3 + random()), level * (0.3 + random()))
                let direct = control.render(scene), table = lut.sample(LogCurves.shaper(scene))
                errors.append(max(abs(direct.x - table.x), abs(direct.y - table.y), abs(direct.z - table.z)) * 255)
            }
            errors.sort()
            // In levels of 255. A table is straight between its points, so it is furthest
            // off where a strong colour reaches the edge of what a screen can show.
            XCTAssertLessThan(errors[errors.count / 2], 0.25, "\(control)")
            XCTAssertLessThan(errors[errors.count * 99 / 100], 3, "\(control)")
            XCTAssertLessThan(errors[errors.count - 1], 6, "\(control)")
            // Greys, which a table follows along its diagonal, are close everywhere: within
            // a level and a half where the curve bends most, just under white.
            for stop in stride(from: Float(-11), through: 1.5, by: 0.07) {
                let scene = Vec3(repeating: powf(2, stop))
                XCTAssertEqual(lut.sample(LogCurves.shaper(scene)).y, control.render(scene).y, accuracy: 1.5 / 255, "\(control) at \(stop)")
            }
            XCTAssertEqual(lut.sample(LogCurves.shaper(Vec3(repeating: RawDevelop.sceneWhite))).y, 1, accuracy: 1e-4)
        }
    }

    func testARawFileIsGradedThroughItsPictureControl() {
        var settings = GradeSettings()
        settings.input.profile = .nikonRaw
        settings.input.pictureControl = .vivid
        let lut = settings.input.rawConversion(chosen: nil)!
        let context = GradeContext(techLUT: LUTInfo(lut))
        let u = GradeUniforms.make(settings: settings, context: context)
        XCTAssertEqual(Int(u[.inputA].y), ShaderMode.sceneLUT.rawValue)
        XCTAssertEqual(u[.inputA].w, 1)
        let pipeline = ReferencePipeline(settings: settings, techLUT: lut)
        for scene in [Vec3(repeating: 0.18), Vec3(0.4, 0.2, 0.1), Vec3(0.02, 0.05, 0.09), Vec3(repeating: 3)] {
            let got = pipeline.grade(scene), want = PictureControl.vivid.render(scene)
            XCTAssertEqual(got.x, want.x, accuracy: 0.006)
            XCTAssertEqual(got.y, want.y, accuracy: 0.006)
            XCTAssertEqual(got.z, want.z, accuracy: 0.006)
        }
        // A stop more exposure is a stop more light into the control.
        settings.basic.exposure = 1
        let brighter = ReferencePipeline(settings: settings, techLUT: lut).grade(Vec3(repeating: 0.09))
        XCTAssertEqual(brighter.y, PictureControl.vivid.render(Vec3(repeating: 0.18)).y, accuracy: 0.006)
    }

    func testARawFileStillHasAPictureBeforeItsLUTIsThere() {
        var settings = GradeSettings()
        settings.input.profile = .nikonRaw
        let u = GradeUniforms.make(settings: settings, context: GradeContext())
        XCTAssertEqual(Int(u[.inputA].y), ShaderMode.logBuiltIn.rawValue)
        XCTAssertEqual(u[.inputA].w, 0)
        let pipeline = ReferencePipeline(settings: settings)
        let mid = pipeline.grade(Vec3(repeating: 0.18)).y
        XCTAssertEqual(mid, PictureControl.standard.render(Vec3(repeating: 0.18)).y, accuracy: 0.06)
        XCTAssertEqual(pipeline.grade(Vec3(repeating: RawDevelop.sceneWhite)).y, 1, accuracy: 0.01)
    }

    func testAChosenConversionLUTComesAfterThePictureControl() throws {
        var settings = GradeSettings()
        settings.input.profile = .nikonRaw
        let negative = CubeLUT.generate(size: 17) { Vec3(repeating: 1) - $0 }
        // Not used while the conversion is built in.
        XCTAssertEqual(settings.input.rawConversion(chosen: negative), PictureControl.standard.conversionLUT())
        settings.input.conversion = .lut
        let both = try XCTUnwrap(settings.input.rawConversion(chosen: negative))
        let scene = Vec3(0.3, 0.18, 0.1)
        let got = both.sample(LogCurves.shaper(scene)), want = Vec3(repeating: 1) - PictureControl.standard.render(scene)
        XCTAssertEqual(got.x, want.x, accuracy: 0.01)
        XCTAssertEqual(got.y, want.y, accuracy: 0.01)
        XCTAssertEqual(got.z, want.z, accuracy: 0.01)
        // Other profiles have no such LUT.
        settings.input.profile = .fLog
        XCTAssertNil(settings.input.rawConversion(chosen: negative))
    }

    func testTheLooksForTheLibraryKeepBlackGreyAndWhite() throws {
        XCTAssertEqual(PictureControl.libraryLooks.map(\.lutName), [
            "Nikon D300 Standard", "Nikon D300 Neutral", "Nikon D300 Vivid", "Nikon D300 Portrait", "Nikon D300 Landscape",
            "Nikon D300 Monochrome",
        ])
        let middle = PictureControl.standard.render(Vec3(repeating: 0.18)).x
        for control in PictureControl.libraryLooks {
            let look = control.cube()
            XCTAssertEqual(look.size, 33)
            XCTAssertEqual(look.title, control.lutName)
            XCTAssertEqual(look.sample(Vec3(repeating: 0)).y, 0, accuracy: 0.002, "\(control)")
            XCTAssertEqual(look.sample(Vec3(repeating: 1)).y, 1, accuracy: 0.002, "\(control)")
            XCTAssertEqual(look.sample(Vec3(repeating: middle)).y, middle, accuracy: 0.03, "\(control)")
            // It is written and read back as any .cube file.
            let read = try CubeLUT.parse(Data(look.cubeFileText().utf8))
            XCTAssertEqual(read.size, 33)
            XCTAssertEqual(read.title, control.lutName)
            XCTAssertEqual(read.sample(Vec3(0.6, 0.4, 0.2)).x, look.sample(Vec3(0.6, 0.4, 0.2)).x, accuracy: 1e-4)
        }
        // Monochrome's look takes the colour out; Vivid's adds to it.
        let orange = Vec3(0.7, 0.45, 0.25)
        let mono = PictureControl.monochrome.cube().sample(orange)
        XCTAssertEqual(mono.x, mono.z, accuracy: 1e-4)
        let standard = PictureControl.standard.cube().sample(orange), vivid = PictureControl.vivid.cube().sample(orange)
        XCTAssertGreaterThan(vivid.x - vivid.z, standard.x - standard.z)
    }

    func testOldGradesOpenWithStandard() throws {
        let old = Data(#"{"profile": 1, "gamut": "auto", "conversion": "builtIn"}"#.utf8)
        let input = try JSONDecoder().decode(InputSettings.self, from: old)
        XCTAssertEqual(input.profile, .fLog)
        XCTAssertEqual(input.pictureControl, .standard)
        // A control from a newer version of the app is not an error either.
        let newer = Data(#"{"profile": 5, "pictureControl": "flat"}"#.utf8)
        let other = try JSONDecoder().decode(InputSettings.self, from: newer)
        XCTAssertEqual(other.profile, .nikonRaw)
        XCTAssertEqual(other.pictureControl, .standard)
        var kept = InputSettings()
        kept.profile = .nikonRaw
        kept.pictureControl = .monochromeOrange
        XCTAssertEqual(try JSONDecoder().decode(InputSettings.self, from: JSONEncoder().encode(kept)), kept)
    }

    func testTheRawProfileIsLinearAndNeedsAConversion() {
        XCTAssertEqual(InputProfile.nikonRaw.rawValue, 5)
        XCTAssertEqual(LogCurves.decode(0.37, .nikonRaw), 0.37)
        XCTAssertEqual(LogCurves.encode(2.5, .nikonRaw), 2.5)
        XCTAssertFalse(InputProfile.nikonRaw.isLog)
        XCTAssertTrue(InputProfile.nikonRaw.isSceneReferred)
        XCTAssertTrue(InputProfile.fLog.isSceneReferred)
        XCTAssertFalse(InputProfile.standard.isSceneReferred)
    }

    func testTheOriginalOfARawFileIsItsPictureControl() {
        var grade = GradeSettings()
        XCTAssertNil(grade.original)
        grade.input.profile = .fLog
        XCTAssertNil(grade.original)

        grade.input.profile = .nikonRaw
        grade.input.pictureControl = .vivid
        grade.input.conversion = .lut
        grade.input.conversionLUT = "Some LUT"
        grade.basic.exposure = 1.5
        grade.look.lut = "A look"
        grade.vignette.amount = 60
        var want = GradeSettings()
        want.input.profile = .nikonRaw
        want.input.pictureControl = .vivid
        XCTAssertEqual(grade.original, want)
    }

    func testTheReferenceGradeOfRawLightIsThePictureControl() {
        // The figures the GPU test holds the shader to.
        var s = GradeSettings()
        s.input.profile = .nikonRaw
        let lut = s.input.rawConversion(chosen: nil)
        let reference = ReferencePipeline(settings: s, techLUT: lut)
        for scene in [Vec3(repeating: 0.18), Vec3(repeating: 0.02), Vec3(repeating: RawDevelop.sceneWhite), Vec3(0.4, 0.2, 0.1)] {
            let got = reference.grade(scene), want = PictureControl.standard.render(scene)
            XCTAssertEqual(got.x, want.x, accuracy: 0.003, "\(scene)")
            XCTAssertEqual(got.y, want.y, accuracy: 0.003, "\(scene)")
            XCTAssertEqual(got.z, want.z, accuracy: 0.003, "\(scene)")
        }
    }
}
