import XCTest
@testable import EVSColorCore

final class CubeLUTTests: XCTestCase {
    func data(_ s: String) -> Data { Data(s.utf8) }

    func testParseSmall3D() throws {
        let text = """
        # A comment
        TITLE "Tiny Invert"
        LUT_3D_SIZE 2

        1 1 1
        0 1 1
        1 0 1
        0 0 1
        1 1 0
        0 1 0
        1 0 0
        0 0 0
        """
        let lut = try CubeLUT.parse(data(text))
        XCTAssertEqual(lut.title, "Tiny Invert")
        XCTAssertEqual(lut.size, 2)
        let o = lut.sample(Vec3(0.25, 0.5, 1.0))
        XCTAssertEqual(o.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(o.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(o.z, 0.0, accuracy: 1e-6)
    }

    func testIdentitySamplesExactly() {
        for size in [2, 17, 33, 65] {
            let lut = CubeLUT.identity(size: size)
            var seed: UInt32 = 12345
            func rnd() -> Float {
                seed = seed &* 1664525 &+ 1013904223
                return Float(seed >> 8) / Float(1 << 24)
            }
            for _ in 0..<500 {
                let c = Vec3(rnd(), rnd(), rnd())
                let o = lut.sample(c)
                XCTAssertEqual(o.x, c.x, accuracy: 2e-6)
                XCTAssertEqual(o.y, c.y, accuracy: 2e-6)
                XCTAssertEqual(o.z, c.z, accuracy: 2e-6)
            }
            // Corners, including the top edge of the lattice.
            for c in [Vec3(0, 0, 0), Vec3(1, 1, 1), Vec3(1, 0, 1)] {
                XCTAssertEqual(lut.sample(c), c)
            }
        }
    }

    func testOutOfRangeInputClamps() {
        let lut = CubeLUT.identity(size: 5)
        XCTAssertEqual(lut.sample(Vec3(-1, 2, 0.5)), Vec3(0, 1, 0.5))
    }

    func testDomainAndWindowsLineEndings() throws {
        let text = "\u{FEFF}TITLE \"Dom\"\r\nDOMAIN_MIN 0 0 0\r\nDOMAIN_MAX 2 2 2\r\nLUT_3D_SIZE 2\r\n"
            + "0 0 0\r\n1 0 0\r\n0 1 0\r\n1 1 0\r\n0 0 1\r\n1 0 1\r\n0 1 1\r\n1 1 1\r\n"
        let lut = try CubeLUT.parse(data(text))
        XCTAssertEqual(lut.title, "Dom")
        XCTAssertEqual(lut.domainMax, Vec3(repeating: 2))
        // Input 1.0 is the middle of a 0…2 domain.
        let o = lut.sample(Vec3(1, 1, 1))
        XCTAssertEqual(o.x, 0.5, accuracy: 1e-6)
    }

    func testWriterRoundTrip() throws {
        let lut = CubeLUT.generate(size: 9, title: "Gamma") { c in pow3(c, 0.5) }
        let parsed = try CubeLUT.parse(data(lut.cubeFileText()))
        XCTAssertEqual(parsed.size, 9)
        XCTAssertEqual(parsed.title, "Gamma")
        for (a, b) in zip(parsed.data, lut.data) { XCTAssertEqual(a, b, accuracy: 1e-6) }
    }

    func testOneDimensionalLUTIsBaked() throws {
        var text = "LUT_1D_SIZE 5\n"
        for i in 0..<5 {
            let v = Float(i) / 4
            text += "\(v * v) \(v) \(1 - v)\n"
        }
        let lut = try CubeLUT.parse(data(text))
        XCTAssertEqual(lut.size, CubeLUT.bakedSize)
        let o = lut.sample(Vec3(0.5, 0.5, 0.5))
        XCTAssertEqual(o.x, 0.25, accuracy: 0.002)
        XCTAssertEqual(o.y, 0.5, accuracy: 0.002)
        XCTAssertEqual(o.z, 0.5, accuracy: 0.002)
    }

    func testErrors() {
        XCTAssertThrowsError(try CubeLUT.parse(Data())) { XCTAssertEqual($0 as? CubeLUTError, .empty) }
        XCTAssertThrowsError(try CubeLUT.parse(data("0 0 0\n1 1 1\n"))) { XCTAssertEqual($0 as? CubeLUTError, .missingSize) }
        XCTAssertThrowsError(try CubeLUT.parse(data("LUT_3D_SIZE 2\n0 0 0\n1 1 1\n"))) {
            XCTAssertEqual($0 as? CubeLUTError, .wrongEntryCount(expected: 8, found: 2))
        }
        XCTAssertThrowsError(try CubeLUT.parse(data("LUT_3D_SIZE 500\n"))) {
            XCTAssertEqual($0 as? CubeLUTError, .unsupportedSize(500))
        }
        XCTAssertThrowsError(try CubeLUT.parse(data("LUT_3D_SIZE 2\n0 0\n"))) {
            XCTAssertEqual($0 as? CubeLUTError, .malformed(line: 2))
        }
    }

    func testLargeLUTParsesQuickly() throws {
        let text = CubeLUT.identity(size: 65).cubeFileText()
        let start = Date()
        let lut = try CubeLUT.parse(data(text))
        XCTAssertEqual(lut.size, 65)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.0)
    }
}
