import XCTest
@testable import EVSColorCore

final class HalfFloatTests: XCTestCase {
    func testKnownValues() {
        XCTAssertEqual(HalfFloat.fromFloat(0), 0x0000)
        XCTAssertEqual(HalfFloat.fromFloat(1), 0x3C00)
        XCTAssertEqual(HalfFloat.fromFloat(-2), 0xC000)
        XCTAssertEqual(HalfFloat.fromFloat(0.5), 0x3800)
        XCTAssertEqual(HalfFloat.toFloat(0x3C00), 1)
        XCTAssertEqual(HalfFloat.toFloat(0x7BFF), 65504)
        XCTAssertEqual(HalfFloat.fromFloat(1e9), 0x7C00)
    }

    func testRoundTrip() {
        var v: Float = -4
        while v <= 4 {
            let r = HalfFloat.toFloat(HalfFloat.fromFloat(v))
            XCTAssertEqual(r, v, accuracy: max(abs(v) * 0.0006, 1e-6))
            v += 0.00731
        }
        // Subnormals
        let tiny: Float = 3e-6
        XCTAssertEqual(HalfFloat.toFloat(HalfFloat.fromFloat(tiny)), tiny, accuracy: 1e-7)
    }
}
