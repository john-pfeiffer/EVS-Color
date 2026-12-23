import XCTest
@testable import EVSColorCore

final class ColorMixerTests: XCTestCase {
    private func mixed(_ c: Vec3, _ change: (inout MixerSettings) -> Void) -> Vec3 {
        var s = MixerSettings()
        change(&s)
        return ColorMixer.apply(c, table: ColorMixer.table(s))
    }

    private func hue(_ c: Vec3) -> Float {
        let mx = max(c.x, max(c.y, c.z)), mn = min(c.x, min(c.y, c.z))
        return ColorMixer.hue(c, mx, mx - mn) * 60
    }

    private func luma(_ c: Vec3) -> Float { dot3(c, lumaWeights) }

    private func close(_ a: Vec3, _ b: Vec3, _ accuracy: Float = 1e-5, _ message: String = "",
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, message, file: file, line: line)
    }

    private let orange = Vec3(0.8, 0.5, 0.2), blue = Vec3(0.2, 0.3, 0.8), green = Vec3(0.25, 0.7, 0.3)

    func testTheColoursLieWhereTheTableHasPoints() {
        XCTAssertEqual(MixerBand.allCases.map(\.hue), [0, 30, 60, 120, 180, 240, 270, 300])
        XCTAssertEqual(MixerBand.red.previous, .magenta)
        XCTAssertEqual(MixerBand.magenta.next, .red)
        XCTAssertEqual(hue(orange), 30, accuracy: 0.01)
        XCTAssertEqual(hue(blue), 230, accuracy: 0.01)
    }

    func testAnUntouchedMixerIsLeftOut() {
        var s = GradeSettings()
        XCTAssertEqual(GradeUniforms.make(settings: s, context: GradeContext())[.lutA].w, 0)
        let plain = ReferencePipeline(settings: s).grade(orange)
        s.mixer.orange.hue = 40
        XCTAssertEqual(GradeUniforms.make(settings: s, context: GradeContext())[.lutA].w, 1)
        XCTAssertNotEqual(ReferencePipeline(settings: s).grade(orange), plain)
        // Every point of a table that does nothing does nothing.
        for point in ColorMixer.table(MixerSettings()) {
            XCTAssertEqual(point, Vec4(0, 1, 0, 0))
        }
        for c in [orange, blue, green, Vec3(1, 0, 0), Vec3(0.02, 0.01, 0.03)] {
            close(mixed(c) { _ in }, c, 1e-6)
        }
    }

    /// All the way is the colour next door.
    func testHueGoesToTheNeighbour() {
        XCTAssertEqual(hue(mixed(orange) { $0.orange.hue = 100 }), 60, accuracy: 0.5, "orange to yellow")
        XCTAssertEqual(hue(mixed(orange) { $0.orange.hue = -100 }), 0, accuracy: 0.5, "orange to red")
        XCTAssertEqual(hue(mixed(orange) { $0.orange.hue = 50 }), 45, accuracy: 0.5)
        // Green's neighbours are further off.
        let pure = Vec3(0.2, 0.8, 0.2)
        XCTAssertEqual(hue(mixed(pure) { $0.green.hue = 100 }), 180, accuracy: 0.5)
        XCTAssertEqual(hue(mixed(pure) { $0.green.hue = -100 }), 60, accuracy: 0.5)
        // Red goes back past the start of the circle.
        XCTAssertEqual(hue(mixed(Vec3(0.8, 0.2, 0.2)) { $0.red.hue = -100 }), 300, accuracy: 0.5)
    }

    func testOtherColoursAndGreyStayPut() {
        for change: (inout MixerSettings) -> Void in [
            { $0.orange.hue = 80 }, { $0.orange.saturation = -100 }, { $0.orange.brightness = 100 },
            { $0.orange = MixerAdjustment(hue: -60, saturation: 50, brightness: -70) },
        ] {
            close(mixed(blue, change), blue)
            close(mixed(green, change), green)
            for level: Float in [0, 0.18, 0.5, 1] {
                close(mixed(Vec3(repeating: level), change), Vec3(repeating: level))
            }
        }
    }

    /// A colour between two of the mixer's gets a part of each.
    func testColoursInBetweenShare() {
        let between = Vec3(0.8, 0.65, 0.2)
        XCTAssertEqual(hue(between), 45, accuracy: 0.01)
        let half = hue(mixed(between) { $0.orange.hue = 100 })
        XCTAssertEqual(half, 45 + 15, accuracy: 0.5, "half of orange's 30°")
        let both = hue(mixed(between) {
            $0.orange.hue = 100
            $0.yellow.hue = 100
        })
        XCTAssertEqual(both, 45 + 15 + 30, accuracy: 0.5, "and half of yellow's 60°")
        // Yellow-green lies between two colours with no point of their own in between.
        let lime = Vec3(0.5, 0.8, 0.2)
        XCTAssertEqual(hue(lime), 90, accuracy: 0.01)
        XCTAssertEqual(hue(mixed(lime) { $0.green.hue = 100 }), 90 + 30, accuracy: 0.5)
    }

    func testTurningTheHueKeepsTheBrightness() {
        for (c, change) in [
            (orange, { $0.orange.hue = 60 } as (inout MixerSettings) -> Void),
            (orange, { $0.orange.hue = -100 }),
            (blue, { $0.blue.hue = 100 }),
            (green, { $0.green.hue = -45 }),
        ] {
            XCTAssertEqual(luma(mixed(c, change)), luma(c), accuracy: 2e-4)
        }
        // Even where the new colour has no room: bright yellow turned towards green.
        let yellow = Vec3(1, 1, 0.1)
        let out = mixed(yellow) { $0.yellow.hue = 100 }
        XCTAssertEqual(luma(out), luma(yellow), accuracy: 2e-4)
        XCTAssertLessThanOrEqual(max(out.x, max(out.y, out.z)), 1)
    }

    func testSaturation() {
        // A blue that leans a sixth of the way towards aqua keeps a sixth of its colour.
        let grey = mixed(blue) { $0.blue.saturation = -100 }
        XCTAssertEqual(grey.z - grey.x, (blue.z - blue.x) / 6, accuracy: 0.005)
        XCTAssertEqual(luma(grey), luma(blue), accuracy: 2e-4)
        let pure = Vec3(0.2, 0.2, 0.8)
        close(mixed(pure) { $0.blue.saturation = -100 }, Vec3(repeating: luma(pure)), 1e-5)
        let more = mixed(pure) { $0.blue.saturation = 100 }
        XCTAssertGreaterThan(more.z - more.x, (pure.z - pure.x) * 1.3)
        XCTAssertEqual(luma(more), luma(pure), accuracy: 2e-4)
        XCTAssertGreaterThanOrEqual(min(more.x, min(more.y, more.z)), 0)
    }

    func testBrightness() {
        let pure = Vec3(0.2, 0.2, 0.8)
        let darker = mixed(pure) { $0.blue.brightness = -100 }
        close(darker, pure * powf(2, -1.5), 1e-5, "darker is the same colour with less light")
        let lighter = mixed(pure) { $0.blue.brightness = 100 }
        XCTAssertGreaterThan(luma(lighter), luma(pure) * 1.3)
        XCTAssertGreaterThan(lighter.z, lighter.x, "still blue")
        // A colour already as bright as it goes gets paler instead.
        let full = Vec3(0, 0, 1)
        let paler = mixed(full) { $0.blue.brightness = 100 }
        close(paler, Vec3(0.5, 0.5, 1), 1e-5)
        // What is nearly grey is hardly touched.
        let faint = Vec3(0.5, 0.5, 0.52)
        XCTAssertEqual(luma(mixed(faint) { $0.blue.brightness = -100 }), luma(faint), accuracy: 0.02)
    }

    /// No colour jumps when its neighbour on the circle does not.
    func testThereAreNoSeams() {
        var s = MixerSettings()
        for (i, band) in MixerBand.allCases.enumerated() {
            s[band] = MixerAdjustment(
                hue: [40.0, -60, 80, -30, 55, -75, 20, -45][i],
                saturation: [-50.0, 40, -80, 60, 0, 30, -20, 70][i],
                brightness: [30.0, -60, 0, 45, -80, 20, 60, -35][i])
        }
        let table = ColorMixer.table(s)
        var last = ColorMixer.apply(Vec3(0.7, 0.2, 0.2), table: table)
        let steps = 7200
        for i in 1...steps {
            let c = Vec3(repeating: 0.2) + ColorMixer.pure(Float(i) / Float(steps) * 6) * 0.5
            let out = ColorMixer.apply(c, table: table)
            let step = max(abs(out.x - last.x), max(abs(out.y - last.y), abs(out.z - last.z)))
            XCTAssertLessThan(step, 0.01, "at \(Double(i) / Double(steps) * 360)°")
            last = out
        }
    }

    func testResultsStayInRange() {
        var seed: UInt64 = 42
        func next() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        for _ in 0..<200 {
            var s = MixerSettings()
            for band in MixerBand.allCases {
                s[band] = MixerAdjustment(
                    hue: Double(next()) * 200 - 100, saturation: Double(next()) * 200 - 100, brightness: Double(next()) * 200 - 100)
            }
            let table = ColorMixer.table(s)
            for _ in 0..<50 {
                let c = Vec3(next(), next(), next())
                let out = ColorMixer.apply(c, table: table)
                for v in [out.x, out.y, out.z] {
                    XCTAssertFalse(v.isNaN)
                    XCTAssertGreaterThanOrEqual(v, 0)
                    XCTAssertLessThanOrEqual(v, 1)
                }
            }
        }
    }

    func testTheMixerIsSavedAndOldGradesHaveNone() throws {
        var g = GradeSettings()
        g.mixer.orange = MixerAdjustment(hue: -20, saturation: 15, brightness: 5)
        g.mixer[.aqua].saturation = -40
        let back = try JSONDecoder().decode(GradeSettings.self, from: try JSONEncoder().encode(g))
        XCTAssertEqual(back, g)
        XCTAssertEqual(back.mixer.aqua.saturation, -40)
        let old = try JSONDecoder().decode(GradeSettings.self, from: Data(#"{"version":1,"basic":{"contrast":10}}"#.utf8))
        XCTAssertTrue(old.mixer.isNeutral)
        let part = try JSONDecoder().decode(GradeSettings.self, from: Data(#"{"mixer":{"blue":{"hue":12}}}"#.utf8))
        XCTAssertEqual(part.mixer.blue, MixerAdjustment(hue: 12))
        XCTAssertTrue(part.mixer.red.isNeutral)
    }

    /// The mixer comes after the sliders and before the masks.
    func testWhereTheMixerSitsInTheGrade() {
        var s = GradeSettings()
        s.basic.saturation = -100
        s.mixer.blue.brightness = -100
        let p = ReferencePipeline(settings: s)
        let out = p.grade(blue)
        XCTAssertEqual(out.x, out.z, accuracy: 1e-4, "nothing blue is left for the mixer to find")
        s.basic.saturation = 0
        XCTAssertLessThan(luma(ReferencePipeline(settings: s).grade(blue)), luma(ReferencePipeline(settings: GradeSettings()).grade(blue)) * 0.6)
    }
}
