import XCTest
@testable import EVSColorCore

final class GoProFileTests: XCTestCase {
    func be32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (24 - 8 * $0)) & 0xFF) } }

    func box(_ type: String, _ contents: [UInt8]) -> [UInt8] {
        be32(contents.count + 8) + Array(type.utf8) + contents
    }

    /// An entry of GoPro's notes; `type` nil makes one that holds other entries.
    func entry(_ key: String, _ type: Character?, _ contents: [UInt8]) -> [UInt8] {
        var out = Array(key.utf8)
        if let type {
            out += [type.asciiValue!, 1, UInt8(contents.count >> 8), UInt8(contents.count & 0xFF)]
        } else {
            let count = contents.count / 4
            out += [0, 4, UInt8(count >> 8), UInt8(count & 0xFF)]
        }
        return out + contents + [UInt8](repeating: 0, count: (4 - contents.count % 4) % 4)
    }

    /// Notes laid out as a camera does: a device block with the odd-sized entries around
    /// the one that matters.
    func notes(_ code: String) -> [UInt8] {
        let first = entry("DEVC", nil, entry("DVID", "L", be32(1)) + entry("DVNM", "c", Array("Global Settings".utf8)))
        return first + entry("DEVC", nil,
            entry("DVNM", "c", Array("HERO12 Black".utf8)) + entry("ZFOV", "f", be32(0x431C_B91B))
                + entry("VFOV", "c", Array(code.utf8)) + entry("PRJT", "c", Array("GPRO".utf8)))
    }

    func movie(_ code: String) -> [UInt8] {
        let moov = box("moov", box("mvhd", [UInt8](repeating: 0, count: 100))
            + box("udta", box("FIRM", Array("H23.01".utf8)) + box("GPMF", notes(code))) + box("trak", [1, 2, 3, 4]))
        return box("ftyp", Array("mp41".utf8)) + box("mdat", [UInt8](repeating: 0x55, count: 5000)) + moov
    }

    func lens(_ bytes: [UInt8]) throws -> GoProLens? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-gopro-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(bytes).write(to: url)
        return GoProFile.lens(of: url)
    }

    func testEveryLensIsRecognised() throws {
        XCTAssertEqual(try lens(movie("W")), .wide)
        XCTAssertEqual(try lens(movie("S")), .superView)
        XCTAssertEqual(try lens(movie("H")), .hyperView)
        XCTAssertEqual(try lens(movie("L")), .linear)
        // Something this app has no correction for, such as a lens attachment.
        XCTAssertNil(try lens(movie("X")))
        XCTAssertEqual(GoProLens.linear.correction, .off)
        XCTAssertEqual(GoProLens.superView.correction, .superView)
    }

    func testOtherFilesSayNothing() throws {
        XCTAssertNil(try lens([]))
        XCTAssertNil(try lens(Array("not a movie at all, just some text".utf8)))
        XCTAssertNil(try lens(box("ftyp", Array("qt  ".utf8)) + box("moov", box("mvhd", [0, 0, 0, 0]))))
        XCTAssertNil(try lens(box("moov", box("udta", box("GPMF", [])))))
        XCTAssertNil(GoProFile.lens(of: URL(fileURLWithPath: "/nowhere/GX010001.MP4")))
    }

    func testFilesCutShortOrDamagedAreHarmless() throws {
        let whole = movie("W")
        for length in stride(from: 0, to: whole.count, by: 7) {
            _ = try lens(Array(whole[0..<length]))
        }
        // Every byte of the notes spoiled in turn: any answer will do, as long as one comes.
        let good = notes("W")
        for i in good.indices {
            for value in [UInt8(0), 0xFF, 0x7F] {
                var bad = good
                bad[i] = value
                _ = GoProFile.lens(inNotes: bad)
            }
        }
    }

    /// A long clip: the header comes after more than 4 GB of video. The file is sparse, so
    /// it takes no room on disk.
    func testHeaderAfterMoreThanFourGigabytes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-gopro-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let ftyp = box("ftyp", Array("mp41".utf8))
        let moov = box("moov", box("udta", box("GPMF", notes("S"))))
        let video = 5 << 30
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let file = try FileHandle(forWritingTo: url)
        // Size 1 says that the real size follows in 64 bits.
        try file.write(contentsOf: Data(ftyp + be32(1) + Array("mdat".utf8) + be32(video >> 32) + be32(video & 0xFFFF_FFFF)))
        try file.seek(toOffset: UInt64(ftyp.count + video))
        try file.write(contentsOf: Data(moov))
        try file.close()
        XCTAssertEqual(GoProFile.lens(of: url), .superView)
    }
}
