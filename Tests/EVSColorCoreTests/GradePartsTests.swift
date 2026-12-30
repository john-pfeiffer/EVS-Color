import XCTest
@testable import EVSColorCore

final class GradePartsTests: XCTestCase {
    /// A grade with something set in every section.
    private func full() -> GradeSettings {
        var g = GradeSettings()
        g.input.profile = .fLog2
        g.lens = LensSettings(mode: .superView)
        g.speed.enabled = true
        g.speed.start = 1
        g.speed.end = 3
        g.basic.exposure = 0.5
        g.mixer.orange.hue = 20
        g.wheels.midtones = ColorWheel(x: 0.1, y: 0.2, level: 5)
        g.look.intensity = 60
        g.blur.amount = 10
        g.echo.amount = 20
        g.glow.amount = 30
        g.haze.amount = 40
        g.blurVignette.amount = 50
        g.vignette.amount = 60
        g.colorSplit.amount = 70
        g.shake.amount = 80
        g.glitch.amount = 90
        g.film.dust = 15
        g.leaks.amount = 25
        g.noise.amount = 35
        g.grain.amount = 45
        g.masks = [MaskLayer(shape: .radial, name: "Face")]
        return g
    }

    func testEachPartTakesOnlyItsOwn() {
        let from = full(), to = GradeSettings()
        let grade = to.taking(.grade, from: from)
        XCTAssertEqual(grade.basic, from.basic)
        XCTAssertEqual(grade.mixer, from.mixer)
        XCTAssertEqual(grade.wheels, from.wheels)
        XCTAssertEqual(grade.look, from.look)
        XCTAssertTrue(grade.isUntouched([.effects, .masks]))
        XCTAssertFalse(grade.isUntouched(.grade))

        let effects = to.taking(.effects, from: from)
        XCTAssertTrue(effects.isUntouched([.grade, .masks]))
        for on in [effects.blur.isOn, effects.echo.isOn, effects.glow.isOn, effects.haze.isOn, effects.blurVignette.isOn,
                   effects.vignette.isOn, effects.colorSplit.isOn, effects.shake.isOn, effects.glitch.isOn, effects.film.isOn,
                   effects.leaks.isOn, effects.noise.isOn, effects.grain.isOn] {
            XCTAssertTrue(on)
        }

        let masks = to.taking(.masks, from: from)
        XCTAssertEqual(masks.masks, from.masks)
        XCTAssertTrue(masks.isUntouched([.grade, .effects]))

        XCTAssertEqual(to.taking([], from: from), to)
    }

    func testWhatBelongsToTheFileStays() {
        let from = full()
        var to = GradeSettings()
        to.input.profile = .gpLog
        to.speed.stops = 2
        let all = to.taking(.all, from: from)
        XCTAssertEqual(all.input, to.input)
        XCTAssertEqual(all.lens, to.lens)
        XCTAssertEqual(all.speed, to.speed)
        XCTAssertEqual(all, from.keepingInput(of: to), "everything is what pasting a whole grade always did")
        // Parts of a file's own grade can be cleared the same way.
        let cleared = from.taking(.effects, from: GradeSettings())
        XCTAssertEqual(cleared.basic, from.basic)
        XCTAssertEqual(cleared.masks, from.masks)
        XCTAssertEqual(cleared.speed, from.speed)
        XCTAssertFalse(cleared.glitch.isOn)
    }

    func testNames() {
        XCTAssertEqual(GradeParts.all.name, "Everything")
        XCTAssertEqual(GradeParts.grade.name, "Grade")
        XCTAssertEqual(GradeParts.effects.name, "Effects")
        XCTAssertEqual(GradeParts.masks.name, "Masks")
        XCTAssertEqual(GradeParts([.grade, .masks]).name, "Grade and masks")
    }
}
