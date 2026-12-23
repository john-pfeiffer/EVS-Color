import XCTest
@testable import EVSColorCore

final class ColorMathTests: XCTestCase {
    func testRec709ToXYZ() {
        let m = ColorMath.rgbToXYZ(.rec709)
        let expected: [Double] = [
            0.4124, 0.3576, 0.1805,
            0.2126, 0.7152, 0.0722,
            0.0193, 0.1192, 0.9505,
        ]
        for i in 0..<9 { XCTAssertEqual(m.m[i], expected[i], accuracy: 0.0006, "element \(i)") }
    }

    func testRec2020ToRec709MatchesPublishedMatrix() {
        // ITU-R BT.2087 (also the matrix GoPro quotes for GP-Log footage).
        let m = ColorMath.convert(from: .rec2020, to: .rec709)
        let expected: [Double] = [
            1.6605, -0.5876, -0.0728,
            -0.1246, 1.1329, -0.0083,
            -0.0182, -0.1006, 1.1187,
        ]
        for i in 0..<9 { XCTAssertEqual(m.m[i], expected[i], accuracy: 0.0006, "element \(i)") }
    }

    func testInverse() {
        let m = ColorMath.rgbToXYZ(.rec2020)
        let p = m * m.inverse
        for i in 0..<9 { XCTAssertEqual(p.m[i], Mat3.identity.m[i], accuracy: 1e-12) }
    }

    func testWhiteBalanceNeutralIsIdentity() {
        XCTAssertEqual(ColorMath.whiteBalance(temperature: 0, tint: 0, primaries: .rec709), .identity)
        // And continuous around zero.
        let nearly = ColorMath.whiteBalance(temperature: 0.01, tint: 0.01, primaries: .rec709)
        for i in 0..<9 { XCTAssertEqual(nearly.m[i], Mat3.identity.m[i], accuracy: 0.001) }
    }

    func testWhiteBalanceDirections() {
        for p in Primaries.allCases {
            let warm = ColorMath.whiteBalance(temperature: 50, tint: 0, primaries: p).apply([1, 1, 1])
            XCTAssertGreaterThan(warm[0], warm[2], "warm should favour red over blue (\(p))")
            let cool = ColorMath.whiteBalance(temperature: -50, tint: 0, primaries: p).apply([1, 1, 1])
            XCTAssertGreaterThan(cool[2], cool[0], "cool should favour blue over red (\(p))")
            let magenta = ColorMath.whiteBalance(temperature: 0, tint: 50, primaries: p).apply([1, 1, 1])
            XCTAssertLessThan(magenta[1], (magenta[0] + magenta[2]) / 2, "positive tint is magenta (\(p))")
            let green = ColorMath.whiteBalance(temperature: 0, tint: -50, primaries: p).apply([1, 1, 1])
            XCTAssertGreaterThan(green[1], (green[0] + green[2]) / 2, "negative tint is green (\(p))")
        }
    }

    func testWhiteBalancePreservesGreyLuminance() {
        let toXYZ = ColorMath.rgbToXYZ(.rec709)
        for (t, tint) in [(100.0, 0.0), (-100.0, 0.0), (0.0, 100.0), (60.0, -40.0)] {
            let g = ColorMath.whiteBalance(temperature: t, tint: tint, primaries: .rec709).apply([1, 1, 1])
            let y = toXYZ[1, 0] * g[0] + toXYZ[1, 1] * g[1] + toXYZ[1, 2] * g[2]
            XCTAssertEqual(y, 1, accuracy: 1e-9)
            XCTAssertTrue(g.allSatisfy { $0 > 0.2 && $0 < 3 }, "gains stay sane at (\(t), \(tint)): \(g)")
        }
    }

    func testPlanckianLocusNearD65() {
        let xy = ColorMath.planckianXY(6504)
        XCTAssertEqual(xy.0, 0.3135, accuracy: 0.001)
        XCTAssertEqual(xy.1, 0.3237, accuracy: 0.001)
    }

    func testYCbCrVideoRange10Bit() {
        // 10-bit samples sit in the top bits of a 16-bit word.
        func sample(_ code: Int) -> Float { Float(code << 6) / 65535 }
        let rows = YCbCr.toRGBRows(matrix: .bt709, bitDepth: 10, containerBits: 16, fullRange: false)
        func rgb(_ y: Int, _ cb: Int, _ cr: Int) -> [Float] {
            let s = Vec3(sample(y), sample(cb), sample(cr))
            return rows.map { dot3($0.xyz, s) + $0.w }
        }
        for v in rgb(940, 512, 512) { XCTAssertEqual(v, 1, accuracy: 1e-4) }
        for v in rgb(64, 512, 512) { XCTAssertEqual(v, 0, accuracy: 1e-4) }
        // Pure red in BT.709: Y=250, Cb=409, Cr=960.
        let red = rgb(250, 409, 960)
        XCTAssertEqual(red[0], 1, accuracy: 0.004)
        XCTAssertEqual(red[1], 0, accuracy: 0.004)
        XCTAssertEqual(red[2], 0, accuracy: 0.004)
    }

    func testYCbCrRoundTrip() {
        for matrix in [YCbCr.Matrix.bt601, .bt709, .bt2020] {
            for (depth, container, full) in [(8, 8, false), (10, 16, false), (8, 8, true), (10, 16, true)] {
                let to = YCbCr.toRGBRows(matrix: matrix, bitDepth: depth, containerBits: container, fullRange: full)
                let from = YCbCr.fromRGBRows(matrix: matrix, bitDepth: depth, containerBits: container, fullRange: full)
                for c in [Vec3(0, 0, 0), Vec3(1, 1, 1), Vec3(0.2, 0.5, 0.8), Vec3(1, 0, 0), Vec3(0, 0, 1)] {
                    let s = Vec3(dot3(from[0].xyz, c) + from[0].w, dot3(from[1].xyz, c) + from[1].w, dot3(from[2].xyz, c) + from[2].w)
                    let back = Vec3(dot3(to[0].xyz, s) + to[0].w, dot3(to[1].xyz, s) + to[1].w, dot3(to[2].xyz, s) + to[2].w)
                    XCTAssertEqual(back.x, c.x, accuracy: 1e-4)
                    XCTAssertEqual(back.y, c.y, accuracy: 1e-4)
                    XCTAssertEqual(back.z, c.z, accuracy: 1e-4)
                    XCTAssertTrue(s.x >= -1e-4 && s.x <= 1.0001, "luma sample in range")
                }
            }
        }
    }
}
