import XCTest
@testable import EVSColorCore

final class EffectSettingsTests: XCTestCase {
    /// A grade saved before the effects had switches, and before the new ones existed.
    func testOldGradesKeepTheirEffects() throws {
        let json = #"{"version":1,"glow":{"amount":45,"threshold":70,"radius":60},"vignette":{"amount":-30},"grain":{"amount":0,"size":80}}"#
        let g = try JSONDecoder().decode(GradeSettings.self, from: Data(json.utf8))
        XCTAssertTrue(g.glow.isOn)
        XCTAssertEqual(g.glow.radius, 60)
        XCTAssertTrue(g.vignette.isOn, "a vignette that lightens counts too")
        XCTAssertFalse(g.grain.isOn)
        XCTAssertEqual(g.grain.size, 80)
        XCTAssertEqual(g.blur, BlurSettings())
        XCTAssertFalse(g.blur.isOn || g.echo.isOn || g.haze.isOn || g.colorSplit.isOn || g.noise.isOn)
    }

    func testEffectsAreSaved() throws {
        var g = GradeSettings()
        g.blur.amount = 20
        g.blur.style = .spin
        g.blur.angle = -35
        g.blur.centerX = 0.2
        g.blur.centerY = 0.9
        g.echo.amount = 50
        g.echo.copies = 5
        g.echo.spacing = 80
        g.haze.amount = 30
        g.haze.size = 10
        g.colorSplit.amount = 15
        g.colorSplit.style = .sideways
        g.noise.amount = 25
        g.noise.size = 70
        g.noise.color = 5
        g.glow.amount = 40
        g.glow.enabled = false
        let back = try JSONDecoder().decode(GradeSettings.self, from: try JSONEncoder().encode(g))
        XCTAssertEqual(back, g)
        XCTAssertFalse(back.glow.isOn)
    }

    func testSwitchingKeepsTheSettings() {
        var blur = BlurSettings()
        XCTAssertFalse(blur.isOn)
        blur.setOn(true)
        XCTAssertEqual(blur, .starting, "a fresh effect starts with something to see")
        XCTAssertTrue(blur.isOn)
        blur.style = .spin
        blur.amount = 72
        blur.setOn(false)
        XCTAssertFalse(blur.isOn)
        XCTAssertEqual(blur.amount, 72)
        blur.setOn(true)
        XCTAssertTrue(blur.isOn)
        XCTAssertEqual(blur.amount, 72)
        XCTAssertEqual(blur.style, .spin)
    }

    func testEchoSettings() {
        var echo = EchoSettings()
        for amount in stride(from: 5.0, through: 100, by: 5) {
            echo.amount = amount
            for copies in 1...EchoSettings.maxCopies {
                echo.copies = Double(copies)
                let w = echo.weights
                XCTAssertEqual(w.count, copies)
                XCTAssertEqual(w, w.sorted(by: >), "each copy is weaker than the one before")
                XCTAssertLessThan(w.reduce(0, +), 1.5, "the current frame shows clearest")
                XCTAssertLessThanOrEqual(w[0], 1.41)
            }
        }
        echo.spacing = 0
        XCTAssertGreaterThan(echo.interval, 0.02)
        echo.spacing = 100
        XCTAssertEqual(echo.interval, 0.25, accuracy: 0.001)
    }

    func testOffMeansNothingForTheShader() {
        var s = GradeSettings()
        s.haze.amount = 50
        s.colorSplit.amount = 50
        s.noise.amount = 50
        s.glow.amount = 50
        s.blurVignette.amount = 50
        s.vignette.amount = 50
        s.grain.amount = 50
        let slots: [UniformSlot] = [.hazeA, .splitA, .noiseA, .glowA, .blurVigA, .vigA, .grainA]
        let on = GradeUniforms.make(settings: s, context: GradeContext())
        for slot in slots { XCTAssertGreaterThan(on[slot].x, 0, "\(slot)") }
        s.haze.enabled = false
        s.colorSplit.enabled = false
        s.noise.enabled = false
        s.glow.enabled = false
        s.blurVignette.enabled = false
        s.vignette.enabled = false
        s.grain.enabled = false
        let off = GradeUniforms.make(settings: s, context: GradeContext())
        for slot in slots { XCTAssertEqual(off[slot].x, 0, "\(slot)") }
    }
}
