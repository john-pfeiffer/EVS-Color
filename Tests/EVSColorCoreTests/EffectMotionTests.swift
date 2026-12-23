import XCTest
@testable import EVSColorCore

final class EffectMotionTests: XCTestCase {
    private func grade(_ configure: (inout GradeSettings) -> Void) -> GradeSettings {
        var s = GradeSettings()
        configure(&s)
        return s
    }

    /// Whatever the camera does, the corners of the frame stay inside the picture.
    func testShakeNeverShowsAnEdge() {
        for aspect in [16.0 / 9, 9.0 / 16, 1, 2.4] {
            for style in ShakeStyle.allCases {
                for (amount, speed) in [(100.0, 100.0), (100, 0), (55, 50), (10, 80)] {
                    let s = grade {
                        $0.shake.amount = amount
                        $0.shake.speed = speed
                        $0.shake.style = style
                        $0.film.wobble = 100
                    }
                    let furthest = EffectMotion.furthest(s)
                    let shown = EffectMotion.crop(for: furthest, aspect: aspect)
                    XCTAssertGreaterThan(shown, 0.6, "it does not zoom in too far")
                    for i in 0..<1500 {
                        let pose = EffectMotion.pose(s, at: Double(i) * 0.0173)
                        XCTAssertLessThanOrEqual(abs(pose.x), furthest.x)
                        XCTAssertLessThanOrEqual(abs(pose.y), furthest.y)
                        for (cx, cy) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] {
                            let px = cx * aspect / 2 * shown, py = cy / 2 * shown
                            let qx = px * cos(pose.angle) - py * sin(pose.angle) + pose.x
                            let qy = px * sin(pose.angle) + py * cos(pose.angle) + pose.y
                            XCTAssertLessThanOrEqual(abs(qx), aspect / 2 + 1e-9)
                            XCTAssertLessThanOrEqual(abs(qy), 0.5 + 1e-9)
                        }
                    }
                }
            }
        }
    }

    /// A camera has weight: it swings, but it is never suddenly somewhere else.
    func testShakeDoesNotJump() {
        for style in ShakeStyle.allCases {
            var shake = ShakeSettings()
            shake.style = style
            shake.amount = 100
            var last = EffectMotion.shake(shake, at: 0), furthest = 0.0
            for i in 1..<40_000 {
                let pose = EffectMotion.shake(shake, at: Double(i) / 2000)
                XCTAssertLessThan(abs(pose.x - last.x), 0.004)
                XCTAssertLessThan(abs(pose.y - last.y), 0.004)
                last = pose
                furthest = max(furthest, abs(pose.y))
            }
            XCTAssertGreaterThan(furthest, 0.02, "\(style) moves")
        }
    }

    /// The same moment always looks the same, and another variation looks different.
    func testMomentsRepeatAndVariationsDiffer() {
        var film = FilmSettings.starting
        var glitch = GlitchSettings.starting
        var leaks = LeakSettings.starting
        for t in [0.0, 1.37, 58.2, 3600.04] {
            XCTAssertEqual(EffectMotion.filmMarks(film, at: t, aspect: 1.78), EffectMotion.filmMarks(film, at: t, aspect: 1.78))
            XCTAssertEqual(EffectMotion.leaks(leaks, at: t, aspect: 1.78), EffectMotion.leaks(leaks, at: t, aspect: 1.78))
        }
        let times = (0..<200).map { Double($0) / 10 }
        let marks = times.map { EffectMotion.filmMarks(film, at: $0, aspect: 1.78) }
        let bursts = times.map { EffectMotion.burst(glitch, at: $0) }
        let light = times.map { EffectMotion.leaks(leaks, at: $0, aspect: 1.78) }
        film.variation = 2
        glitch.variation = 2
        leaks.variation = 2
        XCTAssertNotEqual(marks, times.map { EffectMotion.filmMarks(film, at: $0, aspect: 1.78) })
        XCTAssertNotEqual(bursts, times.map { EffectMotion.burst(glitch, at: $0) })
        XCTAssertNotEqual(light, times.map { EffectMotion.leaks(leaks, at: $0, aspect: 1.78) })
    }

    /// A film frame keeps its dirt for as long as it is in the gate, and no longer.
    func testDustBelongsToAFilmFrame() {
        var film = FilmSettings()
        film.dust = 100
        func dust(_ t: Double) -> [EffectMotion.FilmMark] {
            EffectMotion.filmMarks(film, at: t, aspect: 1.78).filter { $0.kind == .speck }
        }
        XCTAssertEqual(dust(2.001), dust(2.03), "two video frames of the same film frame")
        XCTAssertNotEqual(dust(2.001), dust(2.05))
        // Frame rates that do not divide: every video frame at 24 a second is a new film frame.
        let frames = (0..<480).map { EffectMotion.filmFrame(Double($0) / 24) }
        XCTAssertEqual(frames, Array(0..<480))
        for i in 0..<600 {
            XCTAssertLessThanOrEqual(EffectMotion.filmMarks(film, at: Double(i) / 24, aspect: 2.4).count, EffectMotion.maxFilmMarks)
        }
    }

    /// A scratch keeps its place on the film for a while, but no two frames show it alike.
    func testScratchesComeAndGo() {
        var film = FilmSettings()
        film.dust = 100
        func long(_ frame: Int) -> [EffectMotion.FilmMark] {
            EffectMotion.filmMarks(film, at: (Double(frame) + 0.5) / 24, aspect: 1.78).filter { $0.kind == .scratch && $0.size > 0.6 }
        }
        var with = 0, stayed = 0, pairs = 0
        var strengths = Set<Double>(), widths = Set<Double>()
        for frame in 0..<1200 {
            let now = long(frame), next = long(frame + 1)
            with += now.isEmpty ? 0 : 1
            for m in now {
                strengths.insert(m.strength)
                widths.insert(m.width)
                XCTAssertEqual(m.y, 0, "from top to bottom")
                XCTAssertLessThan(abs(m.angle), 0.01, "upright, or as good as")
                XCTAssertTrue(m.width > 0.0002 && m.width < 0.002)
            }
            if !now.isEmpty, !next.isEmpty {
                pairs += 1
                stayed += now.contains { a in next.contains { abs($0.x - a.x) < 0.012 } } ? 1 : 0
            }
        }
        XCTAssertGreaterThan(with, 120, "scratches are common on dirty film")
        XCTAssertLessThan(with, 900, "and still not on every frame")
        // Not always: one scratch ends and another begins somewhere else.
        XCTAssertGreaterThan(Double(stayed), Double(pairs) * 0.8, "the next frame has it in nearly the same place")
        XCTAssertGreaterThan(strengths.count, with / 2, "never twice as strong")
        XCTAssertGreaterThan(widths.count, with / 2)
        // Short ones too, and some that are gone with their frame.
        let all = (0..<1200).flatMap { EffectMotion.filmMarks(film, at: (Double($0) + 0.5) / 24, aspect: 1.78) }
        let short = all.filter { $0.kind == .scratch && $0.size < 0.3 }
        XCTAssertGreaterThan(short.count, 600)
        XCTAssertTrue(short.contains { $0.strength < 0 } && short.contains { $0.strength > 0 })
        // Clean film has few.
        film.dust = 10
        let clean = (0..<1200).flatMap { EffectMotion.filmMarks(film, at: (Double($0) + 0.5) / 24, aspect: 1.78) }
        XCTAssertLessThan(clean.filter { $0.kind == .scratch }.count * 4, all.filter { $0.kind == .scratch }.count)
    }

    /// Size makes the dirt larger or smaller and leaves it where it was.
    func testSizeScalesTheDirt() {
        XCTAssertEqual(EffectMotion.scale(50), 1)
        XCTAssertEqual(EffectMotion.scale(100), 3, accuracy: 1e-12)
        XCTAssertEqual(EffectMotion.scale(0), 1.0 / 3, accuracy: 1e-12)
        XCTAssertEqual(EffectMotion.scale(400), 3, accuracy: 1e-12)
        var film = FilmSettings()
        film.dust = 80
        for frame in [0, 7, 100, 333] {
            let time = Double(frame) / 24 + 0.01
            let usual = EffectMotion.filmMarks(film, at: time, aspect: 1.78)
            var large = film, small = film
            large.size = 100
            small.size = 0
            let larger = EffectMotion.filmMarks(large, at: time, aspect: 1.78)
            let smaller = EffectMotion.filmMarks(small, at: time, aspect: 1.78)
            XCTAssertEqual(larger.count, usual.count)
            XCTAssertEqual(smaller.count, usual.count)
            for (m, (l, s)) in zip(usual, zip(larger, smaller)) {
                XCTAssertEqual(l.kind, m.kind)
                XCTAssertEqual(l.strength, m.strength)
                if m.kind == .scratch {
                    XCTAssertEqual(l.x, m.x)
                    XCTAssertEqual(l.size, m.size, "a scratch is as long as it was")
                } else {
                    XCTAssertEqual(l.size, m.size * 3, accuracy: 1e-12)
                    XCTAssertEqual(s.size, m.size / 3, accuracy: 1e-12)
                }
                XCTAssertEqual(l.width, m.width * 3.0.squareRoot(), accuracy: 1e-12, "and wider, though not as much")
                XCTAssertEqual(s.width, m.width / 3.0.squareRoot(), accuracy: 1e-12)
            }
        }
        var leaks = LeakSettings.starting
        let usual = EffectMotion.leaks(leaks, at: 3, aspect: 1.78)
        leaks.size = 100
        for (l, m) in zip(EffectMotion.leaks(leaks, at: 3, aspect: 1.78), usual) {
            XCTAssertEqual(l.length, m.length * 2.5, accuracy: 1e-12)
            XCTAssertEqual(l.width, m.width * 2.5, accuracy: 1e-12)
            XCTAssertEqual(l.x, m.x)
            XCTAssertEqual(l.strength, m.strength)
        }
    }

    /// Grades saved before there was a Size look as they did.
    func testSizeIsSavedAndOldGradesAreUnchanged() throws {
        let json = #"{"glitch":{"amount":40,"style":"tape"},"film":{"dust":30},"leaks":{"amount":20}}"#
        let old = try JSONDecoder().decode(GradeSettings.self, from: Data(json.utf8))
        XCTAssertEqual(old.glitch.size, 50)
        XCTAssertEqual(old.film.size, 50)
        XCTAssertEqual(old.leaks.size, 50)
        var g = old
        g.glitch.size = 5
        g.film.size = 90
        g.leaks.size = 70
        XCTAssertEqual(try JSONDecoder().decode(GradeSettings.self, from: try JSONEncoder().encode(g)), g)
        XCTAssertEqual(GlitchSettings.starting.size, 50)
        XCTAssertEqual(FilmSettings.starting.size, 50)
    }

    func testFlickerIsEven() {
        var film = FilmSettings()
        film.flicker = 100
        let stops = (0..<4800).map { EffectMotion.flicker(film, at: Double($0) / 24) }
        XCTAssertEqual(stops.reduce(0, +) / Double(stops.count), 0, accuracy: 0.03, "neither brighter nor darker over time")
        XCTAssertLessThan(stops.map(abs).max()!, 0.45)
        XCTAssertGreaterThan(stops.map(abs).max()!, 0.2)
    }

    /// Glitches come in bursts with calm in between, more often when asked to.
    func testGlitchesComeInBursts() {
        var glitch = GlitchSettings.starting
        func busy(_ often: Double) -> Double {
            glitch.frequency = often
            let hits = (0..<6000).filter { EffectMotion.burst(glitch, at: Double($0) / 30).strength > 0 }
            return Double(hits.count) / 6000
        }
        let rare = busy(0), usual = busy(50), often = busy(100)
        XCTAssertGreaterThan(rare, 0.01)
        XCTAssertLessThan(rare, usual)
        XCTAssertLessThan(usual, often)
        XCTAssertLessThan(usual, 0.4, "mostly calm")
        XCTAssertLessThan(often, 0.75)
    }

    func testStyleSettingsAreSaved() throws {
        let g = grade {
            $0.shake.amount = 30
            $0.shake.style = .hits
            $0.shake.speed = 80
            $0.glitch.amount = 20
            $0.glitch.style = .tape
            $0.glitch.frequency = 10
            $0.glitch.variation = 7
            $0.film.dust = 10
            $0.film.flicker = 20
            $0.film.wobble = 30
            $0.film.variation = 3
            $0.leaks.amount = 60
            $0.leaks.speed = 20
            $0.leaks.variation = 12
            $0.leaks.enabled = false
        }
        let back = try JSONDecoder().decode(GradeSettings.self, from: try JSONEncoder().encode(g))
        XCTAssertEqual(back, g)
        XCTAssertFalse(back.leaks.isOn)
        let old = try JSONDecoder().decode(GradeSettings.self, from: Data(#"{"version":1}"#.utf8))
        XCTAssertFalse(old.shake.isOn || old.glitch.isOn || old.film.isOn || old.leaks.isOn)
    }

    /// Old film has no single amount: it is on when any of its parts is.
    func testOldFilmSwitch() {
        var film = FilmSettings()
        XCTAssertFalse(film.isOn)
        film.setOn(true)
        XCTAssertEqual(film, .starting)
        film.dust = 0
        XCTAssertTrue(film.isOn, "it still flickers")
        film.setOn(false)
        film.setOn(true)
        XCTAssertEqual(film.dust, 0, "what was set stays")
        XCTAssertEqual(film.flicker, FilmSettings.starting.flicker)
    }
}
