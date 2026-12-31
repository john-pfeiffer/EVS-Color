import AVFoundation
import CoreGraphics
import EVSColorCore
import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
@testable import EVSColorRender

final class MediaTests: XCTestCase {
    // MARK: Photos

    /// A 64×32 picture with four coloured quadrants: red, green / blue, yellow.
    func quadrantImage() throws -> CGImage {
        let w = 64, h = 32
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c: (UInt8, UInt8, UInt8)
                switch (x < w / 2, y < h / 2) {
                case (true, true): c = (255, 0, 0)
                case (false, true): c = (0, 255, 0)
                case (true, false): c = (0, 0, 255)
                case (false, false): c = (255, 255, 0)
                }
                let i = (y * w + x) * 4
                bytes[i] = c.0
                bytes[i + 1] = c.1
                bytes[i + 2] = c.2
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func writeImage(_ image: CGImage, type: UTType, orientation: Int? = nil) throws -> URL {
        let ext = type.preferredFilenameExtension ?? "img"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-photo-\(UUID().uuidString).\(ext)")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let o = orientation { props[kCGImagePropertyOrientation] = o }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// Reads the base level of a loaded photo back as RGBA floats.
    func readPhoto(_ photo: LoadedPhoto, _ r: Renderer) throws -> [Float] {
        var options = FrameOptions(settings: GradeSettings())
        options.ditherAmplitude = 0
        return Renderer.readPixels(try r.renderImage(source: photo.source, options: options))
    }

    let red = Vec3(1, 0, 0), green = Vec3(0, 1, 0), blue = Vec3(0, 0, 1), yellow = Vec3(1, 1, 0)

    func testPhotoLoadsUpright() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        let url = try writeImage(try quadrantImage(), type: .png)
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try loader.load(url: url)
        XCTAssertEqual(photo.width, 64)
        XCTAssertEqual(photo.height, 32)
        let px = try readPhoto(photo, r)
        assertColor(pixel(px, 64, 8, 8), red, accuracy: 0.02, "top-left")
        assertColor(pixel(px, 64, 56, 8), green, accuracy: 0.02, "top-right")
        assertColor(pixel(px, 64, 8, 24), blue, accuracy: 0.02, "bottom-left")
        assertColor(pixel(px, 64, 56, 24), yellow, accuracy: 0.02, "bottom-right")
    }

    func testPhotoOrientationTagIsApplied() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        // EXIF orientation 6: the stored picture must be turned 90° clockwise to view.
        let url = try writeImage(try quadrantImage(), type: .tiff, orientation: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try loader.load(url: url)
        XCTAssertEqual(photo.width, 32)
        XCTAssertEqual(photo.height, 64)
        let px = try readPhoto(photo, r)
        assertColor(pixel(px, 32, 8, 8), blue, accuracy: 0.02, "top-left")
        assertColor(pixel(px, 32, 24, 8), red, accuracy: 0.02, "top-right")
        assertColor(pixel(px, 32, 8, 56), yellow, accuracy: 0.02, "bottom-left")
        assertColor(pixel(px, 32, 24, 56), green, accuracy: 0.02, "bottom-right")
    }

    func testPhotoExportRoundTrip() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        let sourceURL = try writeImage(try quadrantImage(), type: .png)
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        let photo = try loader.load(url: sourceURL)
        var options = FrameOptions(settings: GradeSettings())
        options.settings.basic.saturation = -100
        options.ditherAmplitude = 0
        let rendered = try r.renderImage(source: photo.source, options: options)
        let expected = ReferencePipeline(settings: options.settings).grade(red)

        for format in PhotoFormat.allCases {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-out-\(UUID().uuidString).\(format.fileExtension)")
            defer { try? FileManager.default.removeItem(at: out) }
            try PhotoExporter.write(texture: rendered, to: out, format: format, quality: 0.95, metadataFrom: sourceURL)
            let back = try loader.load(url: out)
            XCTAssertEqual(back.width, 64, "\(format)")
            XCTAssertEqual(back.height, 32, "\(format)")
            let px = try readPhoto(back, r)
            assertColor(pixel(px, 64, 8, 8), expected, accuracy: 0.03, "\(format) top-left")
        }
    }

    // MARK: Raw files

    func testNikonRawIsDevelopedByTheApp() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-raw-\(UUID().uuidString).nef")
        try SampleScene(width: 300, height: 200).nikonRaw(pictureControl: .landscape).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try XCTUnwrap(PhotoLoader.developable(url))
        XCTAssertEqual(file.cameraName, "Nikon D300")
        XCTAssertEqual(file.settings.pictureControl, .landscape)

        let photo = try loader.load(url: url, develop: true)
        XCTAssertTrue(photo.isDeveloped)
        XCTAssertTrue(photo.isRAW)
        XCTAssertEqual(photo.width, 300)
        XCTAssertEqual(photo.height, 200)
        XCTAssertEqual(photo.texture.pixelFormat, .rgba16Float)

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
    }

    func testOnlyRawFilesTheAppKnowsAreDeveloped() throws {
        let r = try makeRenderer()
        let loader = PhotoLoader(device: r.device)
        // An ordinary picture is loaded as ever, also when development was asked for.
        let png = try writeImage(try quadrantImage(), type: .png)
        defer { try? FileManager.default.removeItem(at: png) }
        XCTAssertNil(PhotoLoader.developable(png))
        let photo = try loader.load(url: png, develop: true)
        XCTAssertFalse(photo.isDeveloped)
        assertColor(pixel(try readPhoto(photo, r), 64, 8, 8), red, accuracy: 0.02, "top-left")

        // A file that only has the name of a raw file is not taken for one.
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("evs-fake-\(UUID().uuidString).nef")
        try Data("not a raw file".utf8).write(to: fake)
        defer { try? FileManager.default.removeItem(at: fake) }
        XCTAssertNil(PhotoLoader.developable(fake))

        // Another Nikon's raw file is left to macOS.
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("evs-other-\(UUID().uuidString).nef")
        let camera = try XCTUnwrap(NikonCamera.named("NIKON D300"))
        let sensor = NikonRawWriter.sensor(width: 64, height: 48, camera: camera) { _, _ in Vec3(repeating: 0.18) }
        try NikonRawWriter.file(sensor: sensor, model: "NIKON D40").write(to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        XCTAssertNil(PhotoLoader.developable(other))
    }

    func testUnreadablePhotoThrows() throws {
        let r = try makeRenderer()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-not-an-image-\(UUID().uuidString).jpg")
        try Data("not an image".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try PhotoLoader(device: r.device).load(url: url))
    }

    // MARK: Video

    func barCentre(_ movie: DecodedMovie, _ bar: Int, vertical: Bool = false) -> Vec3 {
        if vertical {
            let bh = movie.height / testBars.count
            return pixel(movie.firstFrame, movie.width, movie.width / 2, bar * bh + bh / 2)
        }
        let bw = movie.width / testBars.count
        return pixel(movie.firstFrame, movie.width, bar * bw + bw / 2, movie.height / 2)
    }

    func testTestMovieIsWhatWeThinkItIs() async throws {
        let url = try makeTestMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let movie = try await decodeMovie(url)
        XCTAssertEqual(movie.frameCount, 12)
        XCTAssertEqual(movie.width, 320)
        for (i, bar) in testBars.enumerated() {
            assertColor(barCentre(movie, i), expectedRGB(forBar: bar), accuracy: 0.02, "source bar \(i)")
        }
    }

    func testVideoExportRoundTrip() async throws {
        _ = try makeRenderer()
        let sourceURL = try makeTestMovie()
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        for codec in VideoExportOptions.Codec.allCases {
            var options = VideoExportOptions()
            options.codec = codec
            options.quality = .maximum
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-export-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: out) }
            try await VideoExporter().export(
                source: sourceURL, destination: out, settings: GradeSettings(), techLUT: nil, lookLUT: nil,
                options: options, progress: { _ in })
            let movie = try await decodeMovie(out)
            XCTAssertEqual(movie.frameCount, 12, "\(codec) frame count")
            XCTAssertEqual(movie.width, 320, "\(codec) width")
            XCTAssertEqual(movie.height, 180, "\(codec) height")
            for (i, bar) in testBars.enumerated() {
                assertColor(barCentre(movie, i), saturate3(expectedRGB(forBar: bar)), accuracy: 0.03, "\(codec) bar \(i)")
            }
        }
    }

    func testVideoExportAppliesGradeAndLUT() async throws {
        _ = try makeRenderer()
        let sourceURL = try makeTestMovie()
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        var settings = GradeSettings()
        settings.basic.exposure = -1
        settings.look.lut = "swap"
        let look = CubeLUT.generate(size: 9) { c in Vec3(c.z, c.y, c.x) }
        let reference = ReferencePipeline(settings: settings, lookLUT: look)

        let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-graded-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        var options = VideoExportOptions()
        options.container = .mp4
        options.quality = .maximum
        var lastProgress = 0.0
        try await VideoExporter().export(
            source: sourceURL, destination: out, settings: settings, techLUT: nil, lookLUT: look,
            options: options, progress: { lastProgress = $0 })
        let movie = try await decodeMovie(out)
        XCTAssertEqual(movie.frameCount, 12)
        for (i, bar) in testBars.enumerated() {
            let expected = reference.grade(saturate3(expectedRGB(forBar: bar)))
            assertColor(barCentre(movie, i), expected, accuracy: 0.03, "graded bar \(i)")
        }
        // The red bar must have become blue: proof the look LUT ran.
        let red = barCentre(movie, 2)
        XCTAssertGreaterThan(red.z, red.x + 0.2)
        XCTAssertGreaterThan(lastProgress, 0)
    }

    /// The bars of the test clip must end up in the exported file where the lens map says.
    func testLensCorrectionIsExported() async throws {
        _ = try makeRenderer()
        let sourceURL = try makeTestMovie()
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        var settings = GradeSettings()
        settings.lens = LensSettings(mode: .wide)
        // Zoomed in, so the bars move by far more than the width of their edges.
        settings.lens.zoom = 60
        let map = try XCTUnwrap(LensMap(settings.lens, aspect: 320.0 / 180))
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-lens-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        var options = VideoExportOptions()
        options.codec = .proRes422HQ
        try await VideoExporter().export(
            source: sourceURL, destination: out, settings: settings, techLUT: nil, lookLUT: nil,
            options: options, progress: { _ in })
        let movie = try await decodeMovie(out)
        XCTAssertEqual(movie.width, 320)
        XCTAssertEqual(movie.height, 180)
        var moved = 0
        for y in [6, 90, 173] {
            for x in 0..<320 {
                let position = map.source(at: Vec2((Float(x) + 0.5) / 320, (Float(y) + 0.5) / 180)).x * 4
                // Next to a change of bar the two run together.
                guard abs(position - position.rounded()) > 0.1 || position.rounded() == 0 || position.rounded() == 4 else { continue }
                let bar = min(Int(position), 3)
                assertColor(pixel(movie.firstFrame, 320, x, y), saturate3(expectedRGB(forBar: testBars[bar])),
                            accuracy: 0.05, "bar \(bar) at (\(x), \(y))")
                if bar != min(x / 80, 3) { moved += 1 }
            }
        }
        XCTAssertGreaterThan(moved, 0, "the bars should not be where they were recorded")
    }

    // MARK: Echo

    /// Sends the work off and waits for it, which cannot be done from an async test directly.
    private func finish(_ cb: MTLCommandBuffer) {
        cb.commit()
        cb.waitUntilCompleted()
    }

    /// Where the moving column of a frame begins, on the CPU.
    private func columnStart(_ buffer: CVPixelBuffer) -> Int? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let row = (base + 40 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)).assumingMemoryBound(to: UInt16.self)
        return (0..<CVPixelBufferGetWidth(buffer)).first { row[$0] >> 6 > 500 }
    }

    func testEarlierFramesAreReadFromTheFile() async throws {
        let url = try makeTestMovie(frames: 36, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        // Halfway through frames 20 and 12, exactly on frame 7, and before the clip begins.
        let times = [20.5 / 24, 12.5 / 24, 7.0 / 24, -0.2]
        let frames = try await EarlierFrames.read(from: asset, at: times, frameDuration: 1.0 / 24)
        XCTAssertEqual(frames.count, 3)
        for (frame, number) in zip(frames, [7, 12, 20]) {
            XCTAssertEqual(frame.time, Double(number) / 24, accuracy: 0.002)
            XCTAssertEqual(Double(try XCTUnwrap(columnStart(frame.buffer))), Double(number * 8), accuracy: 2)
        }
        let none = try await EarlierFrames.read(from: asset, at: [-0.5], frameDuration: 1.0 / 24)
        XCTAssertTrue(none.isEmpty)
    }

    /// A paused picture in the viewer, with its echo read from the file, is the frame that
    /// ends up in the exported file.
    func testPausedEchoIsWhatIsExported() async throws {
        let r = try makeRenderer()
        let url = try makeTestMovie(frames: 30, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = GradeSettings()
        settings.echo.amount = 90
        settings.echo.copies = 3
        settings.echo.spacing = 45
        settings.blur.amount = 10
        settings.colorSplit.amount = 40
        let shown = 24, time = Double(shown) / 24

        // As the viewer does it after a jump.
        let asset = AVURLAsset(url: url)
        let cache = try PixelBufferTextureCache(device: r.device)
        let moments = Renderer.echoTimes(settings.echo, at: time)
        let earlier = try await EarlierFrames.read(from: asset, at: moments, frameDuration: 1.0 / 24)
        XCTAssertEqual(earlier.count, 3)
        XCTAssertTrue(r.needsEarlierFrames(for: settings.echo, at: time, frameDuration: 1.0 / 24))
        for frame in earlier {
            let made = try XCTUnwrap(cache.makeSource(from: frame.buffer, quarterTurns: 0))
            let cb = try XCTUnwrap(r.commandQueue.makeCommandBuffer())
            try r.keep(made.source, time: frame.time, echo: settings.echo, current: time, commandBuffer: cb)
            finish(cb)
            withExtendedLifetime(made.keepAlive) {}
        }
        XCTAssertFalse(r.needsEarlierFrames(for: settings.echo, at: time, frameDuration: 1.0 / 24))
        let current = try await EarlierFrames.read(from: asset, at: [time], frameDuration: 1.0 / 24)
        let made = try XCTUnwrap(cache.makeSource(from: try XCTUnwrap(current.first).buffer, quarterTurns: 0))
        var options = FrameOptions(settings: settings)
        options.time = time
        options.ditherAmplitude = 0
        let viewer = Renderer.readPixels(try r.renderImage(source: made.source, options: options))
        withExtendedLifetime(made.keepAlive) {}

        let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-echo-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        var exportOptions = VideoExportOptions()
        exportOptions.codec = .proRes422HQ
        try await VideoExporter().export(
            source: url, destination: out, settings: settings, techLUT: nil, lookLUT: nil,
            options: exportOptions, progress: { _ in })
        let file = try await decodeMovie(out, frame: shown)
        XCTAssertEqual(file.frameCount, 30)
        var echoes = 0
        for x in stride(from: 2, to: 318, by: 1) {
            let a = pixel(viewer, 320, x, 90), b = pixel(file.firstFrame, 320, x, 90)
            XCTAssertEqual(a.y, b.y, accuracy: 0.03, "green at \(x)")
            if a.y > 0.15, x < shown * 8 - 24 { echoes += 1 }
        }
        XCTAssertGreaterThan(echoes, 20, "the echo is there")
    }

    func testRotatedVideoIsExportedUpright() async throws {
        _ = try makeRenderer()
        // A clip flagged as needing a quarter turn clockwise, as a camera held vertically writes.
        let sourceURL = try makeTestMovie(transform: CGAffineTransform(rotationAngle: .pi / 2))
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-rotated-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        var options = VideoExportOptions()
        options.codec = .proRes422HQ
        try await VideoExporter().export(
            source: sourceURL, destination: out, settings: GradeSettings(), techLUT: nil, lookLUT: nil,
            options: options, progress: { _ in })
        let movie = try await decodeMovie(out)
        XCTAssertEqual(movie.width, 180)
        XCTAssertEqual(movie.height, 320)
        // Turned clockwise, the leftmost bar ends up at the top.
        for (i, bar) in testBars.enumerated() {
            assertColor(barCentre(movie, i, vertical: true), saturate3(expectedRGB(forBar: bar)), accuracy: 0.03, "rotated bar \(i)")
        }
        let track = try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first
        let transform = try await XCTUnwrap(track).load(.preferredTransform)
        XCTAssertEqual(VideoGeometry.quarterTurns(for: transform), 0, "rotation is baked in, not flagged")
    }

    // MARK: Speed

    /// Where the moving column begins in every frame of a movie.
    private func columnStarts(_ url: URL) async throws -> [Int] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoExportError.cannotRead("test decode") }
        var starts: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            starts.append(columnStart(buffer) ?? -1)
        }
        return starts
    }

    /// A stretch of a clip at one speed from its first frame to its last.
    private func speed(from start: Double, to end: Double, stops: Double) -> GradeSettings {
        var settings = GradeSettings()
        settings.speed.enabled = true
        settings.speed.start = start
        settings.speed.end = end
        settings.speed.stops = stops
        settings.speed.shape = .custom
        settings.speed.rampIn = 0
        settings.speed.rampOut = 0
        return settings
    }

    private func export(_ source: URL, _ settings: GradeSettings, codec: VideoExportOptions.Codec = .proRes422HQ,
                        container: VideoExportOptions.Container = .mov) async throws -> URL {
        var options = VideoExportOptions()
        options.codec = codec
        options.container = container
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("evs-speed-\(UUID().uuidString).\(options.effectiveContainer.fileExtension)")
        try await VideoExporter().export(
            source: source, destination: out, settings: settings, techLUT: nil, lookLUT: nil,
            options: options, progress: { _ in })
        return out
    }

    /// At half speed over its middle a clip shows each frame there twice and is longer by
    /// as much, and its sound slows down with it.
    func testSlowMotionIsExported() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(frames: 24, audio: .pcm, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: source) }
        // Frames 6 to 18 of the 24.
        let out = try await export(source, speed(from: 0.25, to: 0.75, stops: -1))
        defer { try? FileManager.default.removeItem(at: out) }

        let starts = try await columnStarts(out)
        XCTAssertEqual(starts.count, 36)
        for (k, start) in starts.enumerated() {
            let frame = k < 6 ? k : k < 30 ? 6 + (k - 6) / 2 : k - 12
            XCTAssertEqual(Double(start), Double(frame * 8), accuracy: 2, "frame \(k) of the result")
        }
        let length = try await AVURLAsset(url: out).load(.duration).seconds
        XCTAssertEqual(length, 1.5, accuracy: 0.02)

        let audio = try await decodeAudio(out)
        XCTAssertEqual(audio.trackCount, 1)
        XCTAssertEqual(audio.formatID, kAudioFormatLinearPCM, "uncompressed sound stays uncompressed in a .mov")
        XCTAssertEqual(audio.seconds, 1.5, accuracy: 0.02)
        XCTAssertEqual(audio.rms, 5657, accuracy: 500)
    }

    /// At double speed every other frame of the stretch is left out, here into an .mp4
    /// with the sound that a GoPro records.
    func testFastMotionIsExported() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(frames: 36, audio: .aac, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: source) }
        let original = try await decodeAudio(source)
        // Frames 12 to 24 of the 36.
        let out = try await export(source, speed(from: 0.5, to: 1.0, stops: 1), codec: .h264, container: .mp4)
        defer { try? FileManager.default.removeItem(at: out) }

        let starts = try await columnStarts(out)
        XCTAssertEqual(starts.count, 30)
        for (k, start) in starts.enumerated() {
            let frame = k < 12 ? k : k < 18 ? 12 + (k - 12) * 2 : k + 6
            XCTAssertEqual(Double(start), Double(frame * 8), accuracy: 3, "frame \(k) of the result")
        }

        let audio = try await decodeAudio(out)
        XCTAssertEqual(audio.trackCount, 1)
        XCTAssertEqual(audio.formatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(audio.seconds, original.seconds - 0.25, accuracy: 0.1)
        XCTAssertEqual(audio.rms, original.rms, accuracy: max(original.rms * 0.15, 50))
    }

    /// A ramp that eases in and out: the result is as long as the ramp says, and no
    /// frame of the clip comes before one that was shot earlier.
    func testSineRampIsExported() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(frames: 36, audio: .pcm, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: source) }
        var settings = GradeSettings()
        settings.speed.enabled = true
        settings.speed.start = 0.25
        settings.speed.end = 1.25
        settings.speed.stops = -2
        settings.speed.shape = .sine
        let ramp = try XCTUnwrap(SpeedRamp(settings.speed, duration: 1.5))
        let out = try await export(source, settings)
        defer { try? FileManager.default.removeItem(at: out) }

        let starts = try await columnStarts(out)
        XCTAssertEqual(Double(starts.count), ramp.playedDuration * 24, accuracy: 1.5)
        XCTAssertGreaterThan(starts.count, 48)
        XCTAssertEqual(starts.first, 0)
        XCTAssertEqual(Double(starts.last ?? 0), 35 * 8, accuracy: 2)
        for (k, start) in starts.enumerated() {
            let moment: Double = ramp.clipTime(forPlayed: Double(k) / 24)
            let frame: Double = (moment * 24 + 0.01).rounded(.down)
            XCTAssertEqual(Double(start), frame * 8, accuracy: 2, "frame \(k) of the result")
        }
        let audio = try await decodeAudio(out)
        XCTAssertEqual(audio.seconds, ramp.playedDuration, accuracy: 0.03)
        XCTAssertEqual(audio.rms, 5657, accuracy: 500)
    }

    /// Dust is new on every frame of the result, also where slow motion shows one frame
    /// of the clip twice; without it the two are the same picture.
    func testEffectsKeepTheirPaceInSlowMotion() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(frames: 24, fill: fillMovingColumn)
        defer { try? FileManager.default.removeItem(at: source) }
        func difference(_ settings: GradeSettings) async throws -> Float {
            let out = try await export(source, settings)
            defer { try? FileManager.default.removeItem(at: out) }
            // Frames 8 and 9 of the result are both frame 7 of the clip.
            let a = try await decodeMovie(out, frame: 8).firstFrame, b = try await decodeMovie(out, frame: 9).firstFrame
            var most: Float = 0
            for (x, y) in zip(a, b) {
                most = max(most, abs(x - y))
            }
            return most
        }
        var settings = speed(from: 0.25, to: 0.75, stops: -1)
        let plain = try await difference(settings)
        XCTAssertLessThan(plain, 0.01)
        settings.film.dust = 100
        let dusty = try await difference(settings)
        XCTAssertGreaterThan(dusty, 0.03)
    }

    // MARK: Audio

    func runExport(_ source: URL, codec: VideoExportOptions.Codec, container: VideoExportOptions.Container) async throws -> URL {
        var options = VideoExportOptions()
        options.codec = codec
        options.container = container
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("evs-audio-\(UUID().uuidString).\(options.effectiveContainer.fileExtension)")
        try await VideoExporter().export(
            source: source, destination: out, settings: GradeSettings(), techLUT: nil, lookLUT: nil,
            options: options, progress: { _ in })
        return out
    }

    func testTestMovieHasAudibleAudio() async throws {
        let url = try makeTestMovie(audio: .pcm)
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = try await decodeAudio(url)
        XCTAssertEqual(audio.trackCount, 1)
        XCTAssertEqual(audio.formatID, kAudioFormatLinearPCM)
        XCTAssertEqual(audio.seconds, 0.5, accuracy: 0.02)
        // A sine of amplitude 8000 has an RMS of about 5660.
        XCTAssertEqual(audio.rms, 5657, accuracy: 300)
    }

    func testExportKeepsUncompressedAudioInMov() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(audio: .pcm)
        defer { try? FileManager.default.removeItem(at: source) }
        let out = try await runExport(source, codec: .hevc10, container: .mov)
        defer { try? FileManager.default.removeItem(at: out) }
        let audio = try await decodeAudio(out)
        XCTAssertEqual(audio.trackCount, 1)
        XCTAssertEqual(audio.formatID, kAudioFormatLinearPCM, "audio is copied, not re-encoded")
        XCTAssertEqual(audio.seconds, 0.5, accuracy: 0.02)
        XCTAssertEqual(audio.rms, 5657, accuracy: 300)
        let movie = try await decodeMovie(out)
        XCTAssertEqual(movie.frameCount, 12)
    }

    func testExportConvertsUncompressedAudioForMP4() async throws {
        _ = try makeRenderer()
        // MP4 cannot hold the camera's PCM audio, so it is encoded as AAC.
        let source = try makeTestMovie(audio: .pcm)
        defer { try? FileManager.default.removeItem(at: source) }
        let out = try await runExport(source, codec: .h264, container: .mp4)
        defer { try? FileManager.default.removeItem(at: out) }
        XCTAssertEqual(out.pathExtension, "mp4")
        let audio = try await decodeAudio(out)
        XCTAssertEqual(audio.trackCount, 1)
        XCTAssertEqual(audio.formatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(audio.seconds, 0.5, accuracy: 0.08)
        XCTAssertEqual(audio.rms, 5657, accuracy: 1200)
        let movie = try await decodeMovie(out)
        XCTAssertEqual(movie.frameCount, 12)
    }

    func testExportPassesCompressedAudioThrough() async throws {
        _ = try makeRenderer()
        let source = try makeTestMovie(audio: .aac)
        defer { try? FileManager.default.removeItem(at: source) }
        let original = try await decodeAudio(source)
        XCTAssertEqual(original.formatID, kAudioFormatMPEG4AAC)
        for container in VideoExportOptions.Container.allCases {
            let out = try await runExport(source, codec: .hevc10, container: container)
            defer { try? FileManager.default.removeItem(at: out) }
            let audio = try await decodeAudio(out)
            XCTAssertEqual(audio.trackCount, 1, "\(container)")
            XCTAssertEqual(audio.formatID, kAudioFormatMPEG4AAC, "\(container)")
            XCTAssertEqual(audio.seconds, original.seconds, accuracy: 0.1, "\(container)")
            XCTAssertEqual(audio.rms, original.rms, accuracy: max(original.rms * 0.1, 50), "\(container)")
        }
    }

    func testExportOfMissingFileFails() async {
        let missing = URL(fileURLWithPath: "/nonexistent/evs-missing.mov")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("evs-never-\(UUID().uuidString).mov")
        do {
            try await VideoExporter().export(
                source: missing, destination: out, settings: GradeSettings(), techLUT: nil, lookLUT: nil,
                options: VideoExportOptions(), progress: { _ in })
            XCTFail("expected an error")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        }
    }

    func testBitRates() {
        var o = VideoExportOptions()
        o.quality = .high
        let hevc = o.bitRate(width: 3840, height: 2160, frameRate: 30)
        XCTAssertGreaterThan(hevc, 25_000_000)
        XCTAssertLessThan(hevc, 60_000_000)
        o.codec = .h264
        XCTAssertGreaterThan(o.bitRate(width: 3840, height: 2160, frameRate: 30), hevc)
        o.codec = .proRes422HQ
        o.container = .mp4
        XCTAssertEqual(o.effectiveContainer, .mov)
    }
}
