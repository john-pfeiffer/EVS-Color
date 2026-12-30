import XCTest
@testable import EVSColorCore

final class LibraryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("evs-library-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func addLooks(to library: Library) {
        library.addOnce(PictureControl.libraryLooks.map(\.lutName)) { name in
            PictureControl.libraryLooks.first { $0.lutName == name }?.cube(size: 5)
        }
    }

    func testDocumentsComeBackAsTheyWereSaved() {
        let library = Library(root: root)
        var grade = GradeSettings()
        grade.input.profile = .nikonRaw
        grade.input.pictureControl = .landscape
        grade.basic.exposure = 0.7
        library.save(["a.nef": grade], to: "grades.json")
        XCTAssertEqual(Library(root: root).load([String: GradeSettings].self, from: "grades.json"), ["a.nef": grade])
        XCTAssertNil(library.load([String: GradeSettings].self, from: "nothing.json"))
    }

    func testTheCamerasLooksAreAddedOnce() throws {
        let library = Library(root: root)
        XCTAssertEqual(library.lutNames(), [])
        addLooks(to: library)
        XCTAssertEqual(Set(library.lutNames()), [
            "Nikon D300 Standard", "Nikon D300 Neutral", "Nikon D300 Vivid",
            "Nikon D300 Portrait", "Nikon D300 Landscape", "Nikon D300 Monochrome",
        ])
        // Each is a LUT the app, or another program, can read.
        let vivid = try library.loadLUT("Nikon D300 Vivid")
        XCTAssertEqual(vivid.size, 5)
        let want = PictureControl.vivid.cube(size: 5).sample(Vec3(0.5, 0.25, 0.25))
        let got = vivid.sample(Vec3(0.5, 0.25, 0.25))
        XCTAssertEqual(got.x, want.x, accuracy: 1e-4)
        XCTAssertEqual(got.y, want.y, accuracy: 1e-4)

        // One that was deleted stays deleted, at the next start as well.
        library.removeLUT("Nikon D300 Portrait")
        addLooks(to: library)
        addLooks(to: Library(root: root))
        XCTAssertFalse(library.lutNames().contains("Nikon D300 Portrait"))
        XCTAssertEqual(library.lutNames().count, 5)
    }

    func testALUTOfTheSameNameIsLeftAlone() throws {
        let library = Library(root: root)
        let own = CubeLUT.identity(size: 2)
        try Data(own.cubeFileText().utf8).write(to: library.lutURL("Nikon D300 Standard"))
        addLooks(to: library)
        XCTAssertEqual(try library.loadLUT("Nikon D300 Standard").size, 2)
        XCTAssertEqual(library.lutNames().count, 6)
    }

    func testOnlyLUTsAreImported() throws {
        let library = Library(root: root)
        let good = root.appendingPathComponent("Warm.cube"), bad = root.appendingPathComponent("Notes.cube")
        try Data(CubeLUT.identity(size: 3).cubeFileText().utf8).write(to: good)
        try Data("not a LUT".utf8).write(to: bad)
        XCTAssertEqual(try library.importLUT(from: good), "Warm")
        XCTAssertThrowsError(try library.importLUT(from: bad))
        XCTAssertEqual(library.lutNames(), ["Warm"])
    }
}
