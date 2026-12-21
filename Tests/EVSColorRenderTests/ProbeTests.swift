import XCTest
@testable import EVSColorRender

final class ProbeTests: XCTestCase {
    /// Reports what this machine's GPU and encoders can do. The report is written to
    /// `EVS_PROBE_REPORT` (if set) so CI can surface it.
    func testProbe() throws {
        let lines = MetalProbe.run()
        let text = lines.joined(separator: "\n")
        print("=== EVS probe ===\n\(text)\n=================")
        if let path = ProcessInfo.processInfo.environment["EVS_PROBE_REPORT"] {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        XCTAssertFalse(lines.isEmpty)
    }
}
