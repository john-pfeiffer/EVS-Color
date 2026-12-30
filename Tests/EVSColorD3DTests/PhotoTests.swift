import EVSColorCore
import XCTest
@testable import EVSColorD3D

/// Photo files in and out on Windows, and a raw file all the way to a picture.
final class PhotoTests: XCTestCase {
    func testEveryShaderCompiles() throws {
        let r = try makeRenderer()
        let start = Date()
        let names = try r.compileAllShaders()
        let seconds = Date().timeIntervalSince(start)
        XCTAssertEqual(names.count, Shaders.hlslPasses.count)
        // Read from the log by the build, to keep an eye on how long a start takes.
        print("EVS-NOTE \(names.count) shaders compiled in \(String(format: "%.1f", seconds)) s on \(r.device.name)")
    }

    /// A picture with something in every corner and every channel, and nothing so fine
    /// that a JPEG would blur it.
    private func gradient(_ w: Int, _ h: Int) -> [Float] {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                px[i] = Float(x) / Float(w - 1)
                px[i + 1] = Float(y) / Float(h - 1)
                px[i + 2] = 1 - (Float(x) / Float(w - 1) + Float(y) / Float(h - 1)) / 2
            }
        }
        return px
    }

    private func rendered(_ r: Renderer, _ px: [Float], _ w: Int, _ h: Int) throws -> GPUTexture {
        let texture = try r.makeSourceTexture(width: w, height: h, rgba: px)
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        return try r.renderImage(source: FrameSource(pixels: .rgb(texture), storedWidth: w, storedHeight: h), options: options)
    }

    private func read(_ photo: LoadedPhoto, _ r: Renderer) throws -> [Float] {
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        return Renderer.readPixels(try r.renderImage(source: photo.source, options: options))
    }

    func testAPictureComesBackFromAFileAsItWent() throws {
        let r = try makeRenderer()
        let folder = try scratchFolder("photo")
        defer { try? FileManager.default.removeItem(at: folder) }
        let w = 96, h = 64
        let px = gradient(w, h)
        let picture = try rendered(r, px, w, h)
        let loader = PhotoLoader(device: r.device)

        // 16 bits in PNG and TIFF, 8 in JPEG, which also rounds the colours off.
        for (format, accuracy) in [(PhotoFormat.png, Float(0.0015)), (.tiff, 0.0015), (.jpeg, 0.06)] {
            let url = folder.appendingPathComponent("picture.\(format.fileExtension)")
            try PhotoExporter.write(texture: picture, to: url, format: format, quality: 0.95)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            XCTAssertGreaterThan(size, 200, format.displayName)
            let photo = try loader.load(url: url)
            XCTAssertEqual(photo.width, w)
            XCTAssertEqual(photo.height, h)
            XCTAssertFalse(photo.isDeveloped)
            XCTAssertEqual(photo.texture.format, format == .jpeg ? .rgba8 : .rgba16, format.displayName)
            let back = try read(photo, r)
            for (x, y) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w / 2, h / 2), (17, 40)] {
                assertColor(pixel(back, w, x, y), pixel(px, w, x, y), accuracy: accuracy, "\(format.displayName) at \(x), \(y)")
            }
        }
        XCTAssertThrowsError(try PhotoExporter.write(texture: picture, to: folder.appendingPathComponent("picture.heic"), format: .heic))
        XCTAssertFalse(PhotoFormat.writable.contains(.heic))
    }

    func testAFileThatIsNoPictureIsRefused() throws {
        let r = try makeRenderer()
        let folder = try scratchFolder("refused")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.jpg")
        try Data("not a picture".utf8).write(to: url)
        XCTAssertThrowsError(try PhotoLoader(device: r.device).load(url: url)) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("notes.jpg") ?? false, "\(error)")
        }
        XCTAssertThrowsError(try PhotoLoader(device: r.device).load(url: folder.appendingPathComponent("missing.png")))
    }

    func testNikonRawIsDevelopedByTheApp() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        let folder = try scratchFolder("raw")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("sample.nef")
        try SampleScene(width: 300, height: 200).nikonRaw(pictureControl: .landscape).write(to: url)

        let file = try XCTUnwrap(PhotoLoader.developable(url))
        XCTAssertEqual(file.cameraName, "Nikon D300")
        XCTAssertEqual(file.settings.pictureControl, .landscape)

        let photo = try loader.load(url: url, develop: true)
        XCTAssertTrue(photo.isDeveloped)
        XCTAssertTrue(photo.isRAW)
        XCTAssertEqual(photo.width, 300)
        XCTAssertEqual(photo.height, 200)
        XCTAssertEqual(photo.texture.format, .rgba16Float)

        // Through its Picture Control the picture is the one the core makes of the file.
        var options = FrameOptions(settings: GradeSettings())
        options.settings.input.profile = .nikonRaw
        options.settings.input.pictureControl = .landscape
        options.ditherAmplitude = 0
        let lut = try XCTUnwrap(options.settings.input.rawConversion(chosen: nil))
        r.setTechLUT(lut)
        let px = Renderer.readPixels(try r.renderImage(source: photo.source, options: options))
        let picture = try file.develop()
        let reference = ReferencePipeline(settings: options.settings, aspect: photo.source.aspect, techLUT: lut, lookLUT: nil)
        // Sky, the sun, the hills, the ground, a patch of the chart and of the grey ramp.
        for (x, y) in [(30, 20), (216, 40), (150, 110), (20, 150), (50, 168), (200, 187)] {
            let uv = Vec2((Float(x) + 0.5) / 300, (Float(y) + 0.5) / 200)
            assertColor(pixel(px, 300, x, y), reference.grade(picture.pixel(x, y), uv: uv), accuracy: 0.004, "at \(x), \(y)")
        }
        // The sun is far brighter than white and comes out white, the sky does not.
        assertColor(pixel(px, 300, 216, 40), Vec3(repeating: 1), accuracy: 0.01, "the sun")
        XCTAssertLessThan(pixel(px, 300, 30, 20).x, 0.6)

        // And out again as a file an ordinary program opens.
        let out = folder.appendingPathComponent("sample graded.jpg")
        try PhotoExporter.write(texture: try r.renderImage(source: photo.source, options: options), to: out, format: .jpeg)
        let again = try loader.load(url: out)
        XCTAssertEqual(again.width, 300)
        assertColor(pixel(try read(again, r), 300, 30, 20), pixel(px, 300, 30, 20), accuracy: 0.03, "the sky in the JPEG")
    }

    func testOnlyRawFilesTheAppKnowsAreDeveloped() throws {
        let r = try makeRenderer()
        let folder = try scratchFolder("plain")
        defer { try? FileManager.default.removeItem(at: folder) }
        let w = 32, h = 32
        let url = folder.appendingPathComponent("plain.png")
        try PhotoExporter.write(texture: try rendered(r, solidPixels(width: w, height: h, Vec3(0.8, 0.2, 0.1)), w, h), to: url, format: .png)
        XCTAssertNil(PhotoLoader.developable(url))
        // An ordinary picture is loaded as ever, also when development was asked for.
        let photo = try PhotoLoader(device: r.device).load(url: url, develop: true)
        XCTAssertFalse(photo.isDeveloped)
        XCTAssertFalse(photo.isRAW)
        assertColor(pixel(try read(photo, r), w, 8, 8), Vec3(0.8, 0.2, 0.1), accuracy: 0.002, "the picture")
    }

    /// Without Direct3D nothing can be drawn, and that is said, not crashed on.
    func testWithoutDirect3DThereIsNoDevice() {
        #if !os(Windows)
        XCTAssertThrowsError(try GPUDevice()) { error in
            guard case RendererError.noDevice = error else { return XCTFail("\(error)") }
        }
        #endif
    }
}
