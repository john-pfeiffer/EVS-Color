import XCTest
@testable import EVSColorCore

final class LogCurveTests: XCTestCase {
    func testFLogPublishedValues() {
        // Fujifilm's data sheet: 18% grey sits at 46% (10-bit code 470), 0% black at 9.3% (95).
        XCTAssertEqual(LogCurves.encode(0.18, .fLog), 0.4593, accuracy: 0.0005)
        XCTAssertEqual(LogCurves.encode(0.0, .fLog), 0.092864, accuracy: 1e-5)
        XCTAssertEqual(LogCurves.decode(0.4593, .fLog), 0.18, accuracy: 0.001)
    }

    func testFLog2PublishedValues() {
        // F-Log2 data sheet: 18% grey at 39.1% (10-bit code 400).
        XCTAssertEqual(LogCurves.encode(0.18, .fLog2), 0.391, accuracy: 0.002)
        XCTAssertEqual(LogCurves.encode(0.0, .fLog2), 0.092864, accuracy: 1e-5)
    }

    func testGoProLogBEndpoints() {
        for p in [InputProfile.gpLog, .goProFlat] {
            XCTAssertEqual(LogCurves.encode(0, p), 0, accuracy: 1e-6)
            XCTAssertEqual(LogCurves.encode(1, p), 1, accuracy: 1e-5)
            XCTAssertEqual(LogCurves.decode(0, p), 0, accuracy: 1e-6)
            XCTAssertEqual(LogCurves.decode(1, p), 1, accuracy: 1e-4)
        }
        // Protune Flat puts 18% at roughly 65%.
        XCTAssertEqual(LogCurves.encode(0.18, .goProFlat), 0.6456, accuracy: 0.001)
    }

    func testRoundTripAllProfiles() {
        for p in InputProfile.allCases {
            var v: Float = 0.0
            while v <= 1.0 {
                let lin = LogCurves.decode(v, p)
                let back = LogCurves.encode(lin, p)
                // F-Log has a tiny documented step at the toe join, hence the tolerance.
                XCTAssertEqual(back, v, accuracy: 0.0006, "\(p) at \(v)")
                v += 0.01
            }
        }
    }

    func testDecodeIsMonotonic() {
        for p in InputProfile.allCases {
            var prev = LogCurves.decode(0, p)
            var v: Float = 0.002
            while v <= 1.0 {
                let d = LogCurves.decode(v, p)
                XCTAssertGreaterThanOrEqual(d, prev - 2e-4, "\(p) at \(v)")
                prev = d
                v += 0.002
            }
        }
    }
}
