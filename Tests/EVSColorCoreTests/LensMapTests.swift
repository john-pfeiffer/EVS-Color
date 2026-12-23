import XCTest
@testable import EVSColorCore

final class LensMapTests: XCTestCase {
    let lenses: [LensMode] = [.wide, .superView, .hyperView]
    /// 16:9, 4:3, 8:7, square, and the same frames stored upright.
    let aspects: [Double] = [16.0 / 9, 4.0 / 3, 8.0 / 7, 1, 7.0 / 8, 3.0 / 4, 9.0 / 16]

    func settings(_ mode: LensMode, amount: Double = 100, zoom: Double = 0) -> LensSettings {
        var s = LensSettings(mode: mode)
        s.amount = amount
        s.zoom = zoom
        return s
    }

    func testOffHasNoMap() {
        XCTAssertNil(LensMap(LensSettings(), aspect: 16.0 / 9))
        XCTAssertNil(LensMap(LensSettings(mode: .wide), aspect: 0))
        XCTAssertNil(LensMap(LensSettings(mode: .wide), aspect: .nan))
    }

    func testLensCurveMatchesGoProsPolynomial() {
        // The example in GoPro's gpmf-parser documentation: angle from radius.
        func published(_ r: Double) -> Double { 2.111 * r + 0.143 * r * r - 1.03 * r * r * r + 0.641 * r * r * r * r }
        for r in stride(from: 0.05, through: 0.71, by: 0.01) {
            XCTAssertEqual(LensGeometry.radius(published(r)) / 2.111 / r, 1, accuracy: 0.01, "at radius \(r)")
        }
        for a in stride(from: 0.0, through: 1.5, by: 0.1) {
            XCTAssertEqual(LensGeometry.angle(LensGeometry.radius(a)), a, accuracy: 1e-9)
        }
    }

    func testStretchFillsTheFrameAndInverts() {
        for stretch in [LensStretch.superView, .hyperView] {
            // The middles of the edges stay on the edges.
            XCTAssertEqual(stretch.apply(x: 0.5, y: 0).x, 0.5, accuracy: 0.002)
            XCTAssertEqual(stretch.apply(x: 0, y: 0.5).y, 0.5, accuracy: 0.002)
            for i in 0...20 {
                for j in 0...20 {
                    let x = Double(i) / 40, y = Double(j) / 40
                    let there = stretch.apply(x: x, y: y)
                    // From the centre, which is the hardest place to start.
                    let back = stretch.inverse(x: there.x, y: there.y, guess: (0, 0))
                    XCTAssertEqual(back.x, x, accuracy: 1e-7, "x at \(x), \(y)")
                    XCTAssertEqual(back.y, y, accuracy: 1e-7, "y at \(x), \(y)")
                }
            }
        }
    }

    func testMapStaysInTheFrameAndNeverFoldsOver() throws {
        let n = LensMap.size
        for mode in lenses {
            for aspect in aspects {
                for amount in [0.0, 1, 40, 100] {
                    for zoom in [0.0, 50, 100] {
                        let name = "\(mode) \(aspect) amount \(amount) zoom \(zoom)"
                        let s = settings(mode, amount: amount, zoom: zoom)
                        let map = try XCTUnwrap(LensMap(s, aspect: aspect), name)
                        XCTAssertEqual(map.points.count, n * n)
                        for p in map.points where !(p.x >= 0 && p.x <= 0.5 && p.y >= 0 && p.y <= 0.5) {
                            return XCTFail("\(name): \(p) is outside the frame")
                        }
                        // Always further out, so no part of the picture shows twice.
                        for j in 0..<n {
                            for i in 1..<n {
                                guard map.points[j * n + i].x > map.points[j * n + i - 1].x,
                                      map.points[i * n + j].y > map.points[(i - 1) * n + j].y else {
                                    return XCTFail("\(name): folds over at \(i), \(j)")
                                }
                            }
                        }
                        // Staying inside must come from the framing, not from the limit
                        // put on the answer.
                        let geometry = try XCTUnwrap(LensGeometry(s, aspect: max(aspect, 1 / aspect)))
                        for i in 0...12 {
                            for j in 0...12 {
                                let p = geometry.lensPosition(x: Double(i) / 12, y: Double(j) / 12)
                                XCTAssertLessThanOrEqual(max(p.x, p.y), 1.000001, name)
                                guard let stretch = geometry.stretch else { continue }
                                let q = stretch.inverse(x: p.x / 2, y: p.y / 2, guess: (0, 0))
                                let back = stretch.apply(x: q.x, y: q.y)
                                XCTAssertEqual(back.x, p.x / 2, accuracy: 5e-5, "\(name): not in the recorded frame")
                                XCTAssertEqual(back.y, p.y / 2, accuracy: 5e-5, "\(name): not in the recorded frame")
                            }
                        }
                    }
                }
            }
        }
    }

    func testCentreStaysAndSidesMirror() throws {
        for mode in lenses {
            let map = try XCTUnwrap(LensMap(LensSettings(mode: mode), aspect: 16.0 / 9))
            XCTAssertEqual(map.source(at: Vec2(0.5, 0.5)), Vec2(0.5, 0.5))
            for uv in [Vec2(0.1, 0.3), Vec2(0.02, 0.98), Vec2(0.37, 0.61)] {
                let a = map.source(at: uv), b = map.source(at: Vec2(1 - uv.x, uv.y)), c = map.source(at: Vec2(uv.x, 1 - uv.y))
                XCTAssertEqual(a.x, 1 - b.x, accuracy: 1e-5)
                XCTAssertEqual(a.y, b.y, accuracy: 1e-5)
                XCTAssertEqual(a.x, c.x, accuracy: 1e-5)
                XCTAssertEqual(a.y, 1 - c.y, accuracy: 1e-5)
            }
        }
    }

    func testWideKeepsItsHeightAndNoAmountIsNoChange() throws {
        let map = try XCTUnwrap(LensMap(settings(.wide), aspect: 16.0 / 9))
        // Top and bottom stay where they are; the sides are cut a little.
        XCTAssertEqual(map.source(at: Vec2(0.5, 0)).y, 0, accuracy: 1e-5)
        XCTAssertEqual(map.source(at: Vec2(1, 0.5)).x, 0.9226, accuracy: 0.01)
        let none = try XCTUnwrap(LensMap(settings(.wide, amount: 0), aspect: 16.0 / 9))
        for uv in [Vec2(0, 0), Vec2(0.2, 0.7), Vec2(1, 0.5), Vec2(0.9, 0.95)] {
            let p = none.source(at: uv)
            XCTAssertEqual(p.x, uv.x, accuracy: 1e-4)
            XCTAssertEqual(p.y, uv.y, accuracy: 1e-4)
        }
    }

    func testUprightFramesAreTheSamePictureOnItsSide() throws {
        for mode in lenses {
            let lying = try XCTUnwrap(LensMap(LensSettings(mode: mode), aspect: 16.0 / 9))
            let upright = try XCTUnwrap(LensMap(LensSettings(mode: mode), aspect: 9.0 / 16))
            for uv in [Vec2(0.1, 0.3), Vec2(0.8, 0.05)] {
                let a = lying.source(at: uv), b = upright.source(at: Vec2(uv.y, uv.x))
                XCTAssertEqual(a.x, b.y, accuracy: 1e-5)
                XCTAssertEqual(a.y, b.x, accuracy: 1e-5)
            }
        }
    }

    /// The test that matters: photograph straight lines with a model of the camera, then
    /// find the same points in the straightened picture and see whether they line up.
    func testStraightLinesComeOutStraight() throws {
        let aspect = 16.0 / 9
        // Where the camera records a direction (x right, y down, 1 forward), in uv.
        func photograph(_ mode: LensMode, _ x: Double, _ y: Double) -> Vec2 {
            let tangent = (x * x + y * y).squareRoot()
            let half = (mode == .hyperView ? 61 : 59) * Double.pi / 180
            let angle = atan(tangent)
            let radius = (angle + 0.052 * pow(angle, 3)) / (half + 0.052 * pow(half, 3))
            var px = x / tangent * radius / 2, py = y / tangent * radius / 2
            switch mode {
            case .off: XCTFail("no lens")
            case .wide: py *= aspect
            case .superView: py *= 4.0 / 3
            case .hyperView: py *= 8.0 / 7
            }
            if mode != .wide {
                let stretch = mode == .superView ? LensStretch.superView : .hyperView
                (px, py) = stretch.inverse(x: px, y: py, guess: (0, 0))
            }
            return Vec2(Float(px + 0.5), Float(py + 0.5))
        }
        for mode in lenses {
            let map = try XCTUnwrap(LensMap(LensSettings(mode: mode), aspect: aspect))
            // Finds where a recorded position ended up in the straightened picture.
            func find(_ target: Vec2) -> Vec2 {
                var uv = target
                for _ in 0..<200 { uv += (target - map.source(at: uv)) * 0.7 }
                return uv
            }
            // A level line above the middle, an upright one to the left, and a diagonal.
            let lines: [((Double, Double), (Double, Double))] = [
                ((-0.9, -0.45), (0.9, -0.45)), ((-0.85, -0.5), (-0.85, 0.5)), ((-0.95, -0.05), (0.2, 0.55)),
            ]
            for (a, b) in lines {
                var recorded: [Vec2] = [], straightened: [Vec2] = []
                for i in 0...10 {
                    let t = Double(i) / 10
                    let p = photograph(mode, a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
                    recorded.append(p)
                    straightened.append(find(p))
                }
                // The furthest any point lies from the line through the two ends, as a
                // fraction of the picture's height.
                func bow(_ points: [Vec2]) -> Float {
                    let p = points.map { Vec2($0.x * Float(aspect), $0.y) }
                    let along = p[10] - p[0]
                    let length = (along * along).sum().squareRoot()
                    return p.map { q in
                        let d = q - p[0]
                        return abs(d.x * along.y - d.y * along.x) / length
                    }.max() ?? 0
                }
                XCTAssertLessThan(bow(straightened), 0.0005, "\(mode) \(a) to \(b) is still bent")
                XCTAssertGreaterThan(bow(recorded), 0.005, "\(mode) \(a) to \(b) should have been bent to begin with")
            }
        }
    }

    func testStartingViewIsAboutAsWideForEveryLens() throws {
        for mode in lenses {
            let geometry = try XCTUnwrap(LensGeometry(LensSettings(mode: mode), aspect: 16.0 / 9))
            XCTAssertEqual(2 * atan(geometry.edgeTangent) * 180 / .pi, 100, accuracy: 2, "\(mode)")
        }
    }

    // MARK: Settings

    func testLensSettingsAreSavedAndOldGradesHaveNone() throws {
        var s = GradeSettings()
        s.lens = LensSettings(mode: .superView)
        s.lens.amount = 80
        XCTAssertEqual(try JSONDecoder().decode(GradeSettings.self, from: JSONEncoder().encode(s)), s)
        func lens(_ json: String) throws -> LensSettings {
            try JSONDecoder().decode(GradeSettings.self, from: Data(json.utf8)).lens
        }
        XCTAssertEqual(try lens(#"{"basic":{"exposure":1}}"#), LensSettings())
        XCTAssertEqual(try lens(#"{"lens":{"mode":"somethingNewer","amount":50}}"#).mode, .off)
        // Only the lens named: the rest is as if it had been chosen in the app.
        XCTAssertEqual(try lens(#"{"lens":{"mode":"hyperView"}}"#), LensSettings(mode: .hyperView))
    }

    func testLensStaysWithTheFile() {
        var file = GradeSettings()
        file.lens = LensSettings(mode: .wide)
        var look = GradeSettings()
        look.basic.contrast = 20
        look.lens = LensSettings(mode: .hyperView)
        let pasted = look.keepingInput(of: file)
        XCTAssertEqual(pasted.lens, file.lens)
        XCTAssertEqual(pasted.basic.contrast, 20)
    }
}
