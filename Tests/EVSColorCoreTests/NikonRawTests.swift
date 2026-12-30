import XCTest
@testable import EVSColorCore

/// A small generator that gives the same numbers on every run.
private struct Dice {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }

    mutating func upTo(_ n: Int) -> Int {
        Int(next() % UInt64(n))
    }
}

final class NikonRawTests: XCTestCase {
    private let d300 = NikonCamera.named("NIKON D300")!

    /// Sensor values with everything a real picture has: flat parts, noise, hard edges,
    /// the darkest and the brightest value.
    private func sensor(width: Int, height: Int, bits: Int, seed: UInt64) -> SensorData {
        var dice = Dice(state: seed)
        let white = (1 << bits) - 1
        var values = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var v: Int
                switch (x / 16 + y / 16) % 4 {
                case 0: v = white / 5 + dice.upTo(40)
                case 1: v = (x * white) / width
                case 2: v = dice.upTo(white + 1)
                default: v = (x + y) % 7 == 0 ? white : 0
                }
                values[y * width + x] = UInt16(min(max(v, 0), white))
            }
        }
        return SensorData(width: width, height: height, values: values, white: white)
    }

    // MARK: - The file

    func testAFileWrittenAndReadBackIsTheSameBitForBit() throws {
        for bits in [12, 14] {
            let made = sensor(width: 64, height: 48, bits: bits, seed: UInt64(bits))
            var settings = NikonSettings()
            settings.pictureControl = .vivid
            settings.iso = 400
            settings.activeDLighting = .normal
            settings.whiteBalanceRed = 1.75
            settings.whiteBalanceBlue = 1.25
            let data = NikonRawWriter.file(sensor: made, settings: settings, orientation: 8)
            let file = try NikonFile(data)
            XCTAssertEqual(file.model, "NIKON D300")
            XCTAssertEqual(file.cameraName, "Nikon D300")
            XCTAssertEqual(file.orientation, 8)
            XCTAssertTrue(file.canDevelop)
            let read = try file.sensor()
            XCTAssertEqual(read.width, 64)
            XCTAssertEqual(read.height, 48)
            XCTAssertEqual(read.white, made.white)
            XCTAssertEqual(read.pattern, [0, 1, 1, 2])
            XCTAssertEqual(read.values, made.values, "\(bits) bits")
            XCTAssertEqual(file.settings.pictureControl, .vivid)
            XCTAssertEqual(file.settings.pictureControlName, "VIVID")
            XCTAssertEqual(file.settings.iso ?? 0, 400, accuracy: 0.5)
            XCTAssertEqual(file.settings.activeDLighting, .normal)
            XCTAssertEqual(file.settings.whiteBalanceRed ?? 0, 1.75, accuracy: 0.005)
            XCTAssertEqual(file.settings.whiteBalanceBlue ?? 0, 1.25, accuracy: 0.005)
        }
    }

    func testTheSettingsOfEveryPictureControlAreReadBack() throws {
        let made = sensor(width: 16, height: 16, bits: 14, seed: 3)
        for control in PictureControl.allCases {
            var settings = NikonSettings()
            settings.pictureControl = control
            let file = try NikonFile(NikonRawWriter.file(sensor: made, settings: settings))
            XCTAssertEqual(file.settings.pictureControl, control)
            XCTAssertEqual(NikonSettings(NikonRawWriter.file(sensor: made, settings: settings))?.pictureControl, control)
        }
    }

    func testAControlThePhotographerMadeOpensAsTheOneItWasMadeFrom() throws {
        var settings = NikonSettings()
        settings.pictureControl = .landscape
        settings.pictureControlName = "MY TRIP"
        let file = try NikonFile(NikonRawWriter.file(sensor: sensor(width: 16, height: 16, bits: 14, seed: 4), settings: settings))
        XCTAssertEqual(file.settings.pictureControlName, "MY TRIP")
        XCTAssertEqual(file.settings.pictureControl, .landscape)
    }

    func testOtherFilesAreNotTakenForNikonRaw() {
        XCTAssertThrowsError(try NikonFile(Data())) { XCTAssertEqual($0 as? NikonRawError, .notNikonRaw) }
        XCTAssertThrowsError(try NikonFile(Data("not a picture at all".utf8)))
        XCTAssertThrowsError(try NikonFile(Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 64))))
        XCTAssertNil(NikonSettings(Data(count: 4096)))
        XCTAssertTrue(NikonFile.hasRawExtension("DSC_0042.NEF"))
        XCTAssertTrue(NikonFile.hasRawExtension("dsc_0042.nef"))
        XCTAssertFalse(NikonFile.hasRawExtension("DSC_0042.JPG"))
    }

    func testAnotherNikonIsReadButNotDeveloped() throws {
        let data = NikonRawWriter.file(sensor: sensor(width: 16, height: 16, bits: 14, seed: 5), model: "NIKON D5")
        let file = try NikonFile(data)
        XCTAssertEqual(file.cameraName, "Nikon D5")
        XCTAssertFalse(file.canDevelop)
        XCTAssertThrowsError(try file.develop())
        // The sensor data itself is still readable.
        XCTAssertEqual(try file.sensor().values.count, 256)
    }

    func testADamagedFileFailsWithoutCrashing() throws {
        let good = [UInt8](NikonRawWriter.file(sensor: sensor(width: 48, height: 32, bits: 14, seed: 6)))
        // Cut short at every length.
        for length in stride(from: 0, to: good.count, by: 7) {
            if let file = try? NikonFile(Data(good[0..<length])) {
                _ = try? file.sensor()
                _ = try? file.develop()
            }
        }
        // With bytes changed anywhere: the header, the directories, the notes, the data.
        var dice = Dice(state: 99)
        for _ in 0..<600 {
            var bad = good
            for _ in 0..<(1 + dice.upTo(4)) {
                bad[dice.upTo(bad.count)] = UInt8(dice.upTo(256))
            }
            if let file = try? NikonFile(Data(bad)) {
                _ = try? file.sensor()
                _ = file.preview
                _ = file.settings
            }
        }
    }

    func testAFileThatClaimsAHugePictureIsRefused() throws {
        var bytes = [UInt8](NikonRawWriter.file(sensor: sensor(width: 16, height: 16, bits: 14, seed: 7)))
        // Find the width (tag 0x0100, a long, one value) and make it 16000.
        let tag: [UInt8] = [0x01, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x10]
        let at = try XCTUnwrap((0..<(bytes.count - tag.count)).first { Array(bytes[$0..<($0 + tag.count)]) == tag })
        bytes.replaceSubrange((at + 8)..<(at + 12), with: [0x00, 0x00, 0x3E, 0x80])
        XCTAssertThrowsError(try NikonFile(Data(bytes))) { XCTAssertEqual($0 as? NikonRawError, .damaged) }
    }

    // MARK: - Developing

    func testAGreyCardComesOutGreyAndAtItsBrightness() throws {
        let made = NikonRawWriter.sensor(width: 256, height: 64, camera: d300, red: 1.8, blue: 1.4) { _, _ in Vec3(repeating: 0.18) }
        let picture = RawDevelop.picture(sensor: made, camera: d300, red: 1.8, blue: 1.4)
        // Cropped as the camera crops: 4352 × 2868 photosites make a 4288 × 2848 picture.
        XCTAssertEqual(picture.width, 256 - 64)
        XCTAssertEqual(picture.height, 64 - 20)
        for (x, y) in [(0, 0), (5, 7), (picture.width - 1, picture.height - 1), (16, 30)] {
            let c = picture.pixel(x, y)
            XCTAssertEqual(c.x, 0.18, accuracy: 0.002)
            XCTAssertEqual(c.y, 0.18, accuracy: 0.002)
            XCTAssertEqual(c.z, 0.18, accuracy: 0.002)
        }
    }

    func testColoursSurviveTheSensorAndBack() throws {
        // A scene of smooth colour: every channel on its own slope.
        func scene(_ x: Int, _ y: Int) -> Vec3 {
            let u = Float(x) / 160, v = Float(y) / 120
            return Vec3(0.05 + 0.5 * u, 0.3 - 0.2 * v + 0.1 * u, 0.08 + 0.4 * v)
        }
        let made = NikonRawWriter.sensor(width: 160, height: 120, camera: d300, red: 1.36, blue: 1.42, scene: scene)
        let picture = RawDevelop.picture(sensor: made, camera: d300, red: 1.36, blue: 1.42, sharpen: 0)
        var worst: Float = 0
        for y in stride(from: 4, to: picture.height - 4, by: 3) {
            for x in stride(from: 4, to: picture.width - 4, by: 3) {
                let want = scene(x + d300.left, y + d300.top), got = picture.pixel(x, y)
                worst = max(worst, abs(got.x - want.x), abs(got.y - want.y), abs(got.z - want.z))
            }
        }
        XCTAssertLessThan(worst, 0.004)
    }

    func testSharpeningLeavesFlatPartsAloneAndSteepensAnEdge() throws {
        func scene(_ x: Int, _ y: Int) -> Vec3 {
            Vec3(repeating: x < 80 ? 0.1 : 0.4)
        }
        let made = NikonRawWriter.sensor(width: 160, height: 64, camera: d300, scene: scene)
        let plain = RawDevelop.picture(sensor: made, camera: d300, red: 2, blue: 1.5, sharpen: 0)
        let sharp = RawDevelop.picture(sensor: made, camera: d300, red: 2, blue: 1.5, sharpen: 1)
        let edge = 80 - d300.left
        XCTAssertEqual(sharp.pixel(10, 20).y, plain.pixel(10, 20).y, accuracy: 0.0005)
        XCTAssertEqual(sharp.pixel(edge + 30, 20).y, plain.pixel(edge + 30, 20).y, accuracy: 0.001)
        // Darker just before the edge, brighter just after.
        XCTAssertLessThanOrEqual(sharp.pixel(edge - 1, 20).y, plain.pixel(edge - 1, 20).y + 1e-4)
        XCTAssertGreaterThanOrEqual(sharp.pixel(edge, 20).y, plain.pixel(edge, 20).y - 1e-4)
        XCTAssertGreaterThan(sharp.pixel(edge, 20).y - sharp.pixel(edge - 1, 20).y, plain.pixel(edge, 20).y - plain.pixel(edge - 1, 20).y)
    }

    func testABurntOutAreaIsWhiteAndStaysNeutralWhenBroughtDown() throws {
        // Every photosite full, as in a window: white balance alone would make it pink.
        let white = 16383
        let full = SensorData(width: 96, height: 64, values: [UInt16](repeating: UInt16(white), count: 96 * 64), white: white)
        let picture = RawDevelop.picture(sensor: full, camera: d300, red: 1.36, blue: 1.42)
        let c = picture.pixel(20, 20)
        XCTAssertGreaterThanOrEqual(min(c.x, c.y, c.z), RawDevelop.sceneWhite)
        XCTAssertLessThan((max(c.x, c.y, c.z) - min(c.x, c.y, c.z)) / c.y, 0.1)
        XCTAssertEqual(PictureControl.standard.render(c), Vec3(repeating: 1))
        // A stop down it is a light grey, not a colour.
        let down = PictureControl.standard.render(c * 0.5)
        XCTAssertLessThan(max(down.x, down.y, down.z) - min(down.x, down.y, down.z), 0.03)
    }

    func testAPictureIsTurnedUprightAsTheCameraWasHeld() throws {
        // Red on the left of the sensor, blue at its top.
        func scene(_ x: Int, _ y: Int) -> Vec3 {
            Vec3(x < 120 ? 0.5 : 0.05, 0.1, y < 48 ? 0.5 : 0.05)
        }
        let made = NikonRawWriter.sensor(width: 256, height: 96, camera: d300, scene: scene)
        func corners(_ orientation: Int) -> (width: Int, topLeft: Vec3, topRight: Vec3, bottomLeft: Vec3) {
            let p = RawDevelop.picture(sensor: made, camera: d300, red: 2, blue: 1.5, orientation: orientation, sharpen: 0)
            return (p.width, p.pixel(3, 3), p.pixel(p.width - 4, 3), p.pixel(3, p.height - 4))
        }
        let upright = corners(1)
        XCTAssertEqual(upright.width, 256 - d300.left - d300.right)
        XCTAssertGreaterThan(upright.topLeft.x, 0.4)
        XCTAssertGreaterThan(upright.topLeft.z, 0.4)
        XCTAssertLessThan(upright.topRight.x, 0.1)
        // Turned a quarter clockwise: the sensor's left edge is at the top.
        let clockwise = corners(6)
        XCTAssertEqual(clockwise.width, 96 - d300.top - d300.bottom)
        XCTAssertGreaterThan(clockwise.topLeft.x, 0.4)
        XCTAssertLessThan(clockwise.topLeft.z, 0.1)
        XCTAssertGreaterThan(clockwise.topRight.z, 0.4)
        // A quarter the other way: the sensor's left edge is at the bottom.
        let counter = corners(8)
        XCTAssertLessThan(counter.topLeft.x, 0.1)
        XCTAssertGreaterThan(counter.topLeft.z, 0.4)
        XCTAssertGreaterThan(counter.bottomLeft.x, 0.4)
        // Upside down.
        let over = corners(3)
        XCTAssertLessThan(over.topLeft.x, 0.1)
        XCTAssertLessThan(over.topLeft.z, 0.1)
    }

    func testDevelopingAFileUsesItsWhiteBalance() throws {
        var settings = NikonSettings()
        settings.whiteBalanceRed = 1.6
        settings.whiteBalanceBlue = 1.3
        let made = NikonRawWriter.sensor(width: 96, height: 64, camera: d300, red: 1.6, blue: 1.3) { _, _ in Vec3(0.3, 0.2, 0.1) }
        let picture = try NikonFile(NikonRawWriter.file(sensor: made, settings: settings)).develop()
        let c = picture.pixel(10, 10)
        XCTAssertEqual(c.x, 0.3, accuracy: 0.003)
        XCTAssertEqual(c.y, 0.2, accuracy: 0.003)
        XCTAssertEqual(c.z, 0.1, accuracy: 0.003)
    }

    func testAThumbnailShowsTheFileAsItOpens() throws {
        func scene(_ x: Int, _ y: Int) -> Vec3 {
            x < 320 ? Vec3(0.4, 0.2, 0.1) : Vec3(repeating: 0.18)
        }
        var settings = NikonSettings()
        settings.pictureControl = .vivid
        settings.whiteBalanceRed = 1.5
        settings.whiteBalanceBlue = 1.4
        let made = NikonRawWriter.sensor(width: 640, height: 400, camera: d300, red: 1.5, blue: 1.4, scene: scene)
        let small = try NikonFile(NikonRawWriter.file(sensor: made, settings: settings)).thumbnail(maxSize: 96)
        XCTAssertLessThanOrEqual(max(small.width, small.height), 96)
        XCTAssertGreaterThan(small.width, 60)
        XCTAssertEqual(Double(small.width) / Double(small.height), Double(640 - 64) / Double(400 - 20), accuracy: 0.05)
        XCTAssertEqual(small.pixels.count, small.width * small.height * 4)
        func pixel(_ x: Int, _ y: Int) -> Vec3 {
            let i = (y * small.width + x) * 4
            return Vec3(Float(small.pixels[i]), Float(small.pixels[i + 1]), Float(small.pixels[i + 2])) / 255
        }
        let orange = pixel(small.width / 5, small.height / 2), want = PictureControl.vivid.render(Vec3(0.4, 0.2, 0.1))
        XCTAssertEqual(orange.x, want.x, accuracy: 0.02)
        XCTAssertEqual(orange.y, want.y, accuracy: 0.02)
        XCTAssertEqual(orange.z, want.z, accuracy: 0.02)
        let grey = pixel(small.width - 4, small.height / 2)
        XCTAssertEqual(grey.x, grey.z, accuracy: 0.02)
        // Turned as the camera was held.
        let tall = try NikonFile(NikonRawWriter.file(sensor: made, settings: settings, orientation: 6)).thumbnail(maxSize: 96)
        XCTAssertEqual(tall.width, small.height)
        XCTAssertEqual(tall.height, small.width)
    }

    // MARK: - Names

    func testCameraNames() {
        XCTAssertEqual(CameraName.display(make: "NIKON CORPORATION", model: "NIKON D300"), "Nikon D300")
        XCTAssertEqual(CameraName.display(make: "NIKON", model: "D70"), "Nikon D70")
        // As before for every other camera.
        XCTAssertEqual(CameraName.display(make: "FUJIFILM", model: "X-T4"), "FUJIFILM X-T4")
        XCTAssertEqual(CameraName.display(make: "GoPro", model: "GoPro HERO12 Black"), "GoPro HERO12 Black")
        XCTAssertEqual(CameraName.display(make: " Canon ", model: nil), "Canon")
        XCTAssertNil(CameraName.display(make: nil, model: ""))
        XCTAssertEqual(CameraName.memoryKey(camera: "Nikon D300", raw: false), "Nikon D300")
        XCTAssertNotEqual(CameraName.memoryKey(camera: "Nikon D300", raw: true), "Nikon D300")
    }
}
