import EVSColorCore
import EVSMedia
import XCTest

/// Reading and writing video files. Without FFmpeg in the build there is nothing to test.
final class MovieTests: XCTestCase {
    /// A clip as a camera records it: 10-bit HEVC, twelve frames at 24 a second, with a
    /// tone. Three corners hold a colour each; the fourth is a grey that gets brighter
    /// by twelve levels of 255 from frame to frame, so a frame can be told by its look.
    private var cameraClip: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/camera-hevc10.mov")
    }

    private static let corners: [(x: Double, y: Double, rgb: (Double, Double, Double))] = [
        (0.25, 0.25, (200, 60, 50)), (0.75, 0.25, (50, 160, 70)), (0.25, 0.75, (40, 70, 200)),
    ]

    private static func grey(ofFrame index: Int) -> Double {
        Double(64 + index * 12)
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(Media.isAvailable, "this build has no FFmpeg")
    }

    /// R′G′B′ in levels of 255 at a place given as fractions of the picture.
    private func colour(_ frame: MovieFrame, _ info: MovieInfo, x: Double, y: Double) -> (Double, Double, Double) {
        let px = Int(x * Double(frame.width)), py = Int(y * Double(frame.height))
        let cx = min(px / 2, frame.chromaWidth - 1), cy = min(py / 2, frame.chromaHeight - 1)
        let luma = Float(frame.luma[py * frame.width + px]) / 65535
        let cb = Float(frame.chroma[(cy * frame.chromaWidth + cx) * 2]) / 65535
        let cr = Float(frame.chroma[(cy * frame.chromaWidth + cx) * 2 + 1]) / 65535
        let rows = info.rows(bitDepth: frame.bitDepth)
        func channel(_ row: Vec4) -> Double {
            Double(row.x * luma + row.y * cb + row.z * cr + row.w) * 255
        }
        return (channel(rows[0]), channel(rows[1]), channel(rows[2]))
    }

    private func assertLooksLikeFrame(_ index: Int, _ frame: MovieFrame, _ info: MovieInfo, within tolerance: Double,
                                      file: StaticString = #filePath, line: UInt = #line) {
        for corner in MovieTests.corners {
            let got = colour(frame, info, x: corner.x, y: corner.y)
            XCTAssertEqual(got.0, corner.rgb.0, accuracy: tolerance, "red at \(corner.x), \(corner.y)", file: file, line: line)
            XCTAssertEqual(got.1, corner.rgb.1, accuracy: tolerance, "green at \(corner.x), \(corner.y)", file: file, line: line)
            XCTAssertEqual(got.2, corner.rgb.2, accuracy: tolerance, "blue at \(corner.x), \(corner.y)", file: file, line: line)
        }
        let grey = colour(frame, info, x: 0.75, y: 0.75)
        for value in [grey.0, grey.1, grey.2] {
            XCTAssertEqual(value, MovieTests.grey(ofFrame: index), accuracy: tolerance, "the grey of frame \(index)", file: file, line: line)
        }
    }

    func testACameraClipIsRead() throws {
        let movie = try Movie(url: cameraClip)
        let info = movie.info
        XCTAssertEqual(info.width, 320)
        XCTAssertEqual(info.height, 180)
        XCTAssertEqual(info.quarterTurns, 0)
        XCTAssertEqual(info.frameRate, 24, accuracy: 0.001)
        XCTAssertEqual(info.duration, 0.5, accuracy: 0.05)
        XCTAssertEqual(info.bitDepth, 10)
        XCTAssertEqual(info.codec, "hevc")
        XCTAssertEqual(info.matrix, .bt709)
        XCTAssertFalse(info.fullRange)
        XCTAssertTrue(info.hasAudio)
        var count = 0
        while let frame = try movie.nextFrame() {
            XCTAssertEqual(frame.bitDepth, 10)
            XCTAssertEqual(frame.width, 320)
            XCTAssertEqual(frame.chromaWidth, 160)
            XCTAssertEqual(frame.time, Double(count) / 24, accuracy: 0.001)
            XCTAssertEqual(frame.duration, 1.0 / 24, accuracy: 0.001)
            assertLooksLikeFrame(count, frame, info, within: 3)
            count += 1
        }
        XCTAssertEqual(count, 12)
    }

    /// The clip has a frame that stands by itself only every six frames: to show any
    /// other, those before it have to be worked through unseen.
    func testSeekingGivesTheFrameThatIsOnScreen() throws {
        let movie = try Movie(url: cameraClip)
        for time in [0.31, 0.0, 7.5 / 24, 11.2 / 24, 4.0 / 24 + 0.001, 0.1] {
            let expected = Int((time * 24).rounded(.down))
            XCTAssertTrue(movie.seek(to: time))
            let frame = try XCTUnwrap(movie.nextFrame(), "no frame at \(time)")
            XCTAssertEqual(frame.time, Double(expected) / 24, accuracy: 0.001, "asked for \(time)")
            assertLooksLikeFrame(expected, frame, movie.info, within: 3)
            // And playing on from there gives the one after it.
            if expected < 11 {
                let next = try XCTUnwrap(movie.nextFrame())
                assertLooksLikeFrame(expected + 1, next, movie.info, within: 3)
            }
        }
        // Past the end there is nothing.
        XCTAssertTrue(movie.seek(to: 5))
        XCTAssertNil(try movie.nextFrame())
    }

    /// The tone of the clip: how loud it is, and how often it crosses nought.
    private func tone(_ samples: [Float], channels: Int) -> (level: Double, crossings: Int) {
        var sum = 0.0, crossings = 0
        var before: Float = 0
        for index in stride(from: 0, to: samples.count, by: channels) {
            let value = samples[index]
            sum += Double(value) * Double(value)
            if (before < 0) != (value < 0), index > 0 {
                crossings += 1
            }
            before = value
        }
        return ((sum / Double(max(samples.count / channels, 1))).squareRoot(), crossings)
    }

    func testSoundIsReadAtTheRateAskedFor() throws {
        for rate in [48000, 44100] {
            let movie = try Movie(url: cameraClip)
            var all: [Float] = []
            var first: Double?
            while let part = movie.readAudio(frames: 1000, rate: rate, channels: 2) {
                first = first ?? part.time
                all += part.samples
            }
            let seconds = Double(all.count / 2) / Double(rate)
            XCTAssertEqual(seconds, 0.5, accuracy: 0.06, "at \(rate)")
            XCTAssertEqual(try XCTUnwrap(first), 0, accuracy: 0.03)
            let heard = tone(all, channels: 2)
            // A sine of 440 a second crosses nought 880 times a second.
            XCTAssertEqual(Double(heard.crossings) / seconds, 880, accuracy: 30, "at \(rate)")
            XCTAssertGreaterThan(heard.level, 0.03)
        }
    }

    func testSoundStartsWhereItWasAskedFor() throws {
        let movie = try Movie(url: cameraClip)
        XCTAssertTrue(movie.seekAudio(to: 0.25))
        let part = try XCTUnwrap(movie.readAudio(frames: 4800, rate: 48000, channels: 2))
        XCTAssertEqual(part.time, 0.25, accuracy: 0.001)
        XCTAssertEqual(part.samples.count, 9600)
    }

    /// All the sound there is from a moment on, and nothing but silence after it.
    private func play(from clipTime: Double, ramp: SpeedRamp?, seconds: Double) throws -> [Float] {
        let audio = PlayedAudio(movie: try Movie(url: cameraClip), from: clipTime, ramp: ramp, rate: 48000, channels: 2)
        var all: [Float] = []
        while all.count < Int(seconds * 48000) * 2 {
            all += audio.read(frames: 1000)
        }
        return all
    }

    func testSoundPlaysOnAsSilenceAfterItsEnd() throws {
        let all = try play(from: 0.25, ramp: nil, seconds: 0.5)
        let heard = tone(Array(all.prefix(Int(0.2 * 48000) * 2)), channels: 2)
        XCTAssertEqual(Double(heard.crossings) / 0.2, 880, accuracy: 40)
        XCTAssertGreaterThan(heard.level, 0.03)
        // The clip has a quarter of a second left; with a little room for how its
        // sound is packed, the rest is silence.
        XCTAssertEqual(tone(Array(all.suffix(Int(0.2 * 48000) * 2)), channels: 2).level, 0, accuracy: 1e-6)
    }

    func testSoundSlowsDownWithTheClip() throws {
        var speed = SpeedSettings()
        speed.enabled = true
        speed.start = 0
        speed.end = 0.5
        speed.stops = -1
        // Half speed from the first moment to the last.
        speed.shape = .custom
        speed.rampIn = 0
        speed.rampOut = 0
        let ramp = try XCTUnwrap(SpeedRamp(speed, duration: 0.5))
        XCTAssertEqual(ramp.playedDuration, 1, accuracy: 0.01)
        let all = try play(from: 0, ramp: ramp, seconds: 1.2)
        // An octave lower, for twice as long.
        let middle = Array(all[(Int(0.2 * 48000) * 2)..<(Int(0.8 * 48000) * 2)])
        let heard = tone(middle, channels: 2)
        XCTAssertEqual(Double(heard.crossings) / 0.6, 440, accuracy: 20)
        XCTAssertGreaterThan(heard.level, 0.03)
        XCTAssertEqual(tone(Array(all.suffix(Int(0.1 * 48000) * 2)), channels: 2).level, 0, accuracy: 1e-6)

        // And from the middle of the clip on there is half of that left.
        let rest = try play(from: 0.25, ramp: ramp, seconds: 0.8)
        XCTAssertGreaterThan(tone(Array(rest[(Int(0.1 * 48000) * 2)..<(Int(0.4 * 48000) * 2)]), channels: 2).level, 0.03)
        XCTAssertEqual(tone(Array(rest.suffix(Int(0.2 * 48000) * 2)), channels: 2).level, 0, accuracy: 1e-6)
    }

    func testSoundSpeedsUpWithTheClip() throws {
        var speed = SpeedSettings()
        speed.enabled = true
        speed.start = 0
        speed.end = 0.5
        speed.stops = 1
        speed.shape = .custom
        speed.rampIn = 0
        speed.rampOut = 0
        let ramp = try XCTUnwrap(SpeedRamp(speed, duration: 0.5))
        let all = try play(from: 0, ramp: ramp, seconds: 0.4)
        let heard = tone(Array(all[(Int(0.05 * 48000) * 2)..<(Int(0.2 * 48000) * 2)]), channels: 2)
        XCTAssertEqual(Double(heard.crossings) / 0.15, 1760, accuracy: 60)
    }

    func testASmallPictureOfAFrame() throws {
        let movie = try Movie(url: cameraClip)
        let frame = try XCTUnwrap(movie.nextFrame())
        let small = frame.small(maxSide: 96, info: movie.info)
        XCTAssertEqual(small.width, 96)
        XCTAssertEqual(small.height, 54)
        func pixel(_ x: Double, _ y: Double) -> (Double, Double, Double) {
            let at = (Int(y * Double(small.height)) * small.width + Int(x * Double(small.width))) * 4
            return (Double(small.pixels[at]), Double(small.pixels[at + 1]), Double(small.pixels[at + 2]))
        }
        for corner in MovieTests.corners {
            let got = pixel(corner.x, corner.y)
            XCTAssertEqual(got.0, corner.rgb.0, accuracy: 3)
            XCTAssertEqual(got.1, corner.rgb.1, accuracy: 3)
            XCTAssertEqual(got.2, corner.rgb.2, accuracy: 3)
        }
        // Turned a quarter to the right, what was at the top left is at the top right.
        var turned = movie.info
        turned.quarterTurns = 1
        let upright = frame.small(maxSide: 96, info: turned)
        XCTAssertEqual(upright.width, 54)
        XCTAssertEqual(upright.height, 96)
        let at = (Int(0.25 * 96) * 54 + Int(0.75 * 54)) * 4
        XCTAssertEqual(Double(upright.pixels[at]), MovieTests.corners[0].rgb.0, accuracy: 3)
        XCTAssertEqual(Double(upright.pixels[at + 2]), MovieTests.corners[0].rgb.2, accuracy: 3)
    }

    /// Frames as the app hands them to the writer: R′G′B′A, 16 bits each.
    private func picture(frame index: Int, width: Int, height: Int) -> [UInt16] {
        var pixels = [UInt16](repeating: 65535, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let left = x < width / 2, top = y < height / 2
                let grey = MovieTests.grey(ofFrame: index)
                let rgb = left ? (top ? MovieTests.corners[0].rgb : MovieTests.corners[2].rgb) : (top ? MovieTests.corners[1].rgb : (grey, grey, grey))
                let at = (y * width + x) * 4
                pixels[at] = UInt16((rgb.0 * 257).rounded())
                pixels[at + 1] = UInt16((rgb.1 * 257).rounded())
                pixels[at + 2] = UInt16((rgb.2 * 257).rounded())
            }
        }
        return pixels
    }

    /// The same frames as the app hands them over for a movie: luma, and Cb and Cr
    /// side by side at half the size, with the value in the top bits of 16.
    private func planes(frame index: Int, width: Int, height: Int, rows: [Vec4]) -> (luma: [UInt16], chroma: [UInt16]) {
        let rgba = picture(frame: index, width: width, height: height)
        func sample(_ row: Vec4, _ x: Int, _ y: Int) -> UInt16 {
            let at = (y * width + x) * 4
            let value = row.x * Float(rgba[at]) / 65535 + row.y * Float(rgba[at + 1]) / 65535 + row.z * Float(rgba[at + 2]) / 65535 + row.w
            return UInt16((min(max(value, 0), 1) * 65535).rounded())
        }
        var luma = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                luma[y * width + x] = sample(rows[0], x, y)
            }
        }
        var chroma = [UInt16](repeating: 0, count: (width / 2) * (height / 2) * 2)
        for y in 0..<height / 2 {
            for x in 0..<width / 2 {
                chroma[(y * (width / 2) + x) * 2] = sample(rows[1], x * 2, y * 2)
                chroma[(y * (width / 2) + x) * 2 + 1] = sample(rows[2], x * 2, y * 2)
            }
        }
        return (luma, chroma)
    }

    private func write(_ codec: MovieWriter.Codec, to url: URL, frames: Int = 12, asPlanes: Bool = false) throws -> String {
        let width = 256, height = 144
        try? FileManager.default.removeItem(at: url)
        let writer = try MovieWriter(url: url, codec: codec, width: width, height: height, rateNumerator: 24, rateDenominator: 1,
                                     bitRate: 4_000_000, audio: (48000, 2))
        let encoder = writer.encoder
        var phase = 0.0
        for index in 0..<frames {
            // The grey starts over after twelve frames.
            if asPlanes {
                let made = planes(frame: index % 12, width: width, height: height, rows: writer.rows)
                try made.luma.withUnsafeBufferPointer { luma in
                    try made.chroma.withUnsafeBufferPointer { chroma in
                        try writer.write(luma: luma.baseAddress!, lumaStride: width * 2, chroma: chroma.baseAddress!, chromaStride: width * 2)
                    }
                }
            } else {
                let pixels = picture(frame: index % 12, width: width, height: height)
                try pixels.withUnsafeBufferPointer { try writer.write(pixels: $0.baseAddress!, stride: width * 8) }
            }
            // The sound of one frame: a tone of 440 a second.
            var sound = [Float](repeating: 0, count: 2000 * 2)
            for moment in 0..<2000 {
                let value = Float(sin(phase) * 0.25)
                phase += 2 * .pi * 440 / 48000
                sound[moment * 2] = value
                sound[moment * 2 + 1] = value
            }
            try writer.write(audio: sound)
        }
        try writer.finish()
        return encoder
    }

    private func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("evs-media-\(ProcessInfo.processInfo.processIdentifier)-\(name)")
    }

    func testAMovieIsWrittenAndComesBackAsItWent() throws {
        let url = scratch("prores.mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = try write(.proRes422HQ, to: url)
        XCTAssertEqual(encoder, "prores_ks")
        let movie = try Movie(url: url)
        XCTAssertEqual(movie.info.codec, "prores")
        XCTAssertEqual(movie.info.width, 256)
        XCTAssertEqual(movie.info.height, 144)
        XCTAssertEqual(movie.info.frameRate, 24, accuracy: 0.001)
        XCTAssertEqual(movie.info.bitDepth, 10)
        XCTAssertEqual(movie.info.matrix, .bt709)
        XCTAssertEqual(movie.info.duration, 0.5, accuracy: 0.06)
        var count = 0
        while let frame = try movie.nextFrame() {
            assertLooksLikeFrame(count, frame, movie.info, within: 2)
            count += 1
        }
        XCTAssertEqual(count, 12)
        // Its sound, read from the file opened anew: the first reading is at its end.
        XCTAssertTrue(movie.info.hasAudio)
        let sound = try Movie(url: url)
        var all: [Float] = []
        while let part = sound.readAudio(frames: 4096, rate: 48000, channels: 2) {
            all += part.samples
        }
        let seconds = Double(all.count / 2) / 48000
        XCTAssertEqual(seconds, 0.5, accuracy: 0.06)
        let heard = tone(all, channels: 2)
        XCTAssertEqual(Double(heard.crossings) / seconds, 880, accuracy: 30)
        XCTAssertEqual(heard.level, 0.25 / 2.0.squareRoot(), accuracy: 0.03)
    }

    /// The way the app writes: the frame comes as the two planes its shaders made.
    func testAMovieIsWrittenFromPlanes() throws {
        let url = scratch("planes.mov")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try write(.proRes422HQ, to: url, asPlanes: true)
        let movie = try Movie(url: url)
        XCTAssertEqual(movie.info.bitDepth, 10)
        var count = 0
        while let frame = try movie.nextFrame() {
            assertLooksLikeFrame(count, frame, movie.info, within: 2)
            // Where two colours meet one above the other, the chroma of the row above
            // must not have run into the row below by more than the rows between them.
            let above = colour(frame, movie.info, x: 0.25, y: 0.40), below = colour(frame, movie.info, x: 0.25, y: 0.60)
            XCTAssertEqual(above.0, MovieTests.corners[0].rgb.0, accuracy: 2)
            XCTAssertEqual(below.2, MovieTests.corners[2].rgb.2, accuracy: 2)
            count += 1
        }
        XCTAssertEqual(count, 12)
    }

    /// H.264 and 10-bit HEVC are written by encoders that not every machine has. Where
    /// there is one, what it writes has to come back; which there are is noted.
    func testTheEncodersThisMachineHas() throws {
        var notes: [String] = []
        for (codec, name, ending, tolerance) in [(MovieWriter.Codec.h264, "h264", "mp4", 6.0), (.hevc10, "hevc", "mov", 6.0)] {
            guard MovieWriter.canWrite(codec, width: 256, height: 144) else {
                notes.append("\(name): none")
                continue
            }
            let url = scratch("\(name).\(ending)")
            defer { try? FileManager.default.removeItem(at: url) }
            let encoder = try write(codec, to: url, frames: 24, asPlanes: true)
            notes.append("\(name): \(encoder)")
            let movie = try Movie(url: url)
            XCTAssertEqual(movie.info.codec, name)
            XCTAssertEqual(movie.info.bitDepth, codec == .hevc10 ? 10 : 8)
            var count = 0
            while let frame = try movie.nextFrame() {
                // The first frames of a stream that is told how many bits it may use
                // can be rough; the later ones show what the encoder makes of a picture.
                if count >= 12 {
                    assertLooksLikeFrame(count % 12, frame, movie.info, within: tolerance)
                }
                count += 1
            }
            XCTAssertEqual(count, 24, "frames of \(name)")
        }
        print("EVS-NOTE-MEDIA \(Media.libraries); encoders: \(notes.joined(separator: ", "))")
    }
}
