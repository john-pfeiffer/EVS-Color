import CEVSMedia
import EVSColorCore
import Foundation

/// Reading and writing video files, where the app was built with FFmpeg's libraries.
public enum Media {
    public static var isAvailable: Bool {
        evs_media_available() != 0
    }

    /// Which libraries, for the app's notes about itself.
    public static var libraries: String {
        var text = [CChar](repeating: 0, count: 160)
        evs_media_describe(&text, Int32(text.count))
        return String(cString: text)
    }
}

/// A file's place as FFmpeg takes it: in UTF-8, written as the system writes it.
private func place(of url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
}

public struct MediaError: Error, CustomStringConvertible, LocalizedError {
    public var description: String
    public var errorDescription: String? { description }

    public init(_ description: String) {
        self.description = description
    }
}

/// What a video file says about itself.
public struct MovieInfo: Equatable {
    /// As stored, before any turn.
    public var width = 0
    public var height = 0
    /// Clockwise quarter turns to show the picture upright.
    public var quarterTurns = 0
    /// Seconds.
    public var duration = 0.0
    public var rateNumerator = 0
    public var rateDenominator = 1
    public var bitDepth = 8
    public var fullRange = false
    public var matrix = YCbCr.Matrix.bt709
    public var primaries = Primaries.rec709
    /// The transfer characteristic as coded, in the numbering of ITU-T H.273.
    public var transfer = 2
    /// The chroma samples sit on the left edge of their pair of luma samples.
    public var chromaLeft = true
    public var hasAudio = false
    public var audioRate = 0
    public var audioChannels = 0
    public var codec = ""
    public var make: String?
    public var model: String?

    /// Frames a second; 0 when the file does not say.
    public var frameRate: Double {
        rateNumerator > 0 ? Double(rateNumerator) / Double(max(rateDenominator, 1)) : 0
    }

    /// How long one frame is shown.
    public var frameDuration: Double {
        frameRate > 0 ? 1 / frameRate : 1.0 / 30
    }

    /// The size of the picture as it is shown.
    public var displayWidth: Int { quarterTurns % 2 == 0 ? width : height }
    public var displayHeight: Int { quarterTurns % 2 == 0 ? height : width }

    /// How a sample of the planes becomes R′G′B′, for planes of `bitDepth` bits.
    public func rows(bitDepth: Int) -> [Vec4] {
        YCbCr.toRGBRows(matrix: matrix, bitDepth: bitDepth, containerBits: 16, fullRange: fullRange)
    }

    /// What to add when reading chroma so that it lines up with luma, as a fraction
    /// of the picture.
    public var chromaOffset: SIMD2<Float> {
        chromaLeft ? SIMD2<Float>(0.5 / Float(max(width, 1)), 0) : SIMD2<Float>(0, 0)
    }
}

/// A frame of video: luma, and Cb and Cr side by side at half the size each way, as
/// 16-bit samples with the value in the top bits.
public struct MovieFrame {
    public var luma: [UInt16]
    public var chroma: [UInt16]
    public var width: Int
    public var height: Int
    public var chromaWidth: Int
    public var chromaHeight: Int
    /// 8 or 10: how many of the top bits hold the value.
    public var bitDepth: Int
    /// Seconds from the start of the movie, and how long the frame is shown.
    public var time: Double
    public var duration: Double
}

/// An open video file. Not for use from two threads at once; for picture and sound at
/// the same time, open the file twice.
public final class Movie {
    public let url: URL
    public let info: MovieInfo
    private let pointer: OpaquePointer

    public init(url: URL) throws {
        var message = [CChar](repeating: 0, count: 256)
        guard let opened = evs_movie_open(place(of: url), &message, Int32(message.count)) else {
            throw MediaError("\(url.lastPathComponent): \(String(cString: message))")
        }
        pointer = opened
        self.url = url
        var raw = EVSMovieInfo()
        evs_movie_info(opened, &raw)
        guard raw.hasVideo != 0, raw.width > 0, raw.height > 0 else {
            evs_movie_close(opened)
            throw MediaError("\(url.lastPathComponent) has no picture")
        }
        var info = MovieInfo()
        info.width = Int(raw.width)
        info.height = Int(raw.height)
        info.quarterTurns = Int(raw.quarterTurns)
        info.duration = raw.duration
        info.rateNumerator = Int(raw.rateNumerator)
        info.rateDenominator = Int(raw.rateDenominator)
        info.bitDepth = Int(raw.bitDepth)
        info.fullRange = raw.fullRange != 0
        switch raw.matrix {
        case 1: info.matrix = .bt709
        case 5, 6: info.matrix = .bt601
        case 9, 10: info.matrix = .bt2020
        // Not said: as players take it, by the size of the picture.
        default: info.matrix = raw.height >= 720 || raw.width >= 1280 ? .bt709 : .bt601
        }
        info.primaries = raw.primaries == 9 ? .rec2020 : .rec709
        info.transfer = Int(raw.transfer)
        info.chromaLeft = raw.chromaLeft != 0
        info.hasAudio = raw.hasAudio != 0
        info.audioRate = Int(raw.audioRate)
        info.audioChannels = Int(raw.audioChannels)
        info.codec = withUnsafeBytes(of: raw.codec) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let make = withUnsafeBytes(of: raw.make) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let model = withUnsafeBytes(of: raw.model) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        info.make = make.isEmpty ? nil : make
        info.model = model.isEmpty ? nil : model
        self.info = info
    }

    deinit {
        evs_movie_close(pointer)
    }

    /// Moves to the frame that is on screen at `time`: the next frame read is that one.
    @discardableResult
    public func seek(to time: Double) -> Bool {
        evs_movie_seek(pointer, time) != 0
    }

    /// The next frame as it lies in the movie's own memory, good until its next call;
    /// nil at the end.
    public func withNextFrame<T>(_ body: (EVSMovieFrame) throws -> T) throws -> T? {
        var frame = EVSMovieFrame()
        let got = evs_movie_next_frame(pointer, &frame)
        if got == 0 {
            return nil
        }
        guard got > 0 else {
            throw MediaError("\(url.lastPathComponent): a frame could not be read")
        }
        return try body(frame)
    }

    /// The next frame, copied; nil at the end.
    public func nextFrame() throws -> MovieFrame? {
        try withNextFrame { frame in
            let lumaCount = Int(frame.width) * Int(frame.height)
            let chromaCount = Int(frame.chromaWidth) * Int(frame.chromaHeight) * 2
            return MovieFrame(
                luma: Array(UnsafeBufferPointer(start: frame.luma, count: lumaCount)),
                chroma: Array(UnsafeBufferPointer(start: frame.chroma, count: chromaCount)),
                width: Int(frame.width), height: Int(frame.height),
                chromaWidth: Int(frame.chromaWidth), chromaHeight: Int(frame.chromaHeight),
                bitDepth: Int(frame.bitDepth), time: frame.time, duration: frame.duration)
        }
    }

    @discardableResult
    public func seekAudio(to time: Double) -> Bool {
        evs_movie_seek_audio(pointer, time) != 0
    }

    /// Up to `frames` moments of sound, the channels side by side, and when the first of
    /// them plays; nil at the end.
    public func readAudio(frames: Int, rate: Int, channels: Int) -> (samples: [Float], time: Double)? {
        var samples = [Float](repeating: 0, count: frames * channels)
        var time = 0.0
        let got = evs_movie_read_audio(pointer, &samples, Int32(frames), Int32(rate), Int32(channels), &time)
        guard got > 0 else { return nil }
        samples.removeLast((frames - Int(got)) * channels)
        return (samples, time)
    }
}

/// Writes a video file, frame by frame.
public final class MovieWriter {
    public enum Codec: Int32, CaseIterable {
        case h264 = 0
        case hevc10 = 1
        case proRes422HQ = 2
    }

    /// Whether this PC can write the codec at this size. H.264 is written by Windows'
    /// own encoder and 10-bit HEVC by the graphics card's, which not every PC has;
    /// ProRes is written everywhere.
    public static func canWrite(_ codec: Codec, width: Int, height: Int) -> Bool {
        // Windows' own encoders do not start on a thread that has a window, whose COM is
        // of another kind. So the question is asked on a thread of its own.
        final class Answer: @unchecked Sendable {
            var yes = false
        }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            answer.yes = evs_writer_available(codec.rawValue, Int32(width), Int32(height)) != 0
            done.signal()
        }
        thread.start()
        done.wait()
        return answer.yes
    }

    public let url: URL
    public let channels: Int
    private var pointer: OpaquePointer?

    /// `bitRate` in bits a second, for H.264 and HEVC. `audio` nil for a silent movie.
    ///
    /// Windows' own encoders do not start on a thread that has a window: there a movie
    /// is opened, written and finished on another thread, and on the same one.
    public init(url: URL, codec: Codec, width: Int, height: Int, rateNumerator: Int, rateDenominator: Int, bitRate: Int,
                audio: (rate: Int, channels: Int)?) throws {
        var settings = EVSMovieWriterSettings()
        settings.codec = codec.rawValue
        settings.width = Int32(width)
        settings.height = Int32(height)
        settings.rateNumerator = Int32(rateNumerator)
        settings.rateDenominator = Int32(rateDenominator)
        settings.bitRate = Int64(bitRate)
        settings.audioRate = Int32(audio?.rate ?? 0)
        settings.audioChannels = Int32(audio?.channels ?? 0)
        var message = [CChar](repeating: 0, count: 256)
        guard let opened = evs_writer_open(place(of: url), &settings, &message, Int32(message.count)) else {
            // A file that was begun and came to nothing is not left behind.
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue == 0 {
                try? FileManager.default.removeItem(at: url)
            }
            throw MediaError("\(url.lastPathComponent): \(String(cString: message))")
        }
        pointer = opened
        self.url = url
        channels = audio?.channels ?? 0
    }

    deinit {
        if let pointer {
            evs_writer_close(pointer, nil, 0)
        }
    }

    /// The encoder in use, for the app's notes.
    public var encoder: String {
        var text = [CChar](repeating: 0, count: 64)
        evs_writer_describe(pointer, &text, Int32(text.count))
        return String(cString: text)
    }

    /// The next frame: R′G′B′A for display, 16 bits each, `stride` bytes a row.
    public func write(pixels: UnsafePointer<UInt16>, stride: Int) throws {
        guard evs_writer_video(pointer, pixels, Int32(stride)) != 0 else {
            throw MediaError("\(url.lastPathComponent): a frame could not be written")
        }
    }

    /// How many bits a sample the encoder takes: 8 or 10.
    public var bitDepth: Int {
        Int(evs_writer_bit_depth(pointer))
    }

    /// How R′G′B′ for display becomes the samples `write(luma:chroma:)` takes.
    public var rows: [Vec4] {
        YCbCr.fromRGBRows(matrix: .bt709, bitDepth: bitDepth, containerBits: 16, fullRange: false)
    }

    /// The next frame as two planes: luma, and Cb and Cr side by side at half the size
    /// each way, as 16-bit samples with the value in the top bits. Strides in bytes.
    public func write(luma: UnsafePointer<UInt16>, lumaStride: Int, chroma: UnsafePointer<UInt16>, chromaStride: Int) throws {
        guard evs_writer_planes(pointer, luma, Int32(lumaStride), chroma, Int32(chromaStride)) != 0 else {
            throw MediaError("\(url.lastPathComponent): a frame could not be written")
        }
    }

    /// More sound, the channels side by side.
    public func write(audio samples: [Float]) throws {
        guard channels > 0, !samples.isEmpty else { return }
        guard evs_writer_audio(pointer, samples, Int32(samples.count / channels)) != 0 else {
            throw MediaError("\(url.lastPathComponent): the sound could not be written")
        }
    }

    /// Finishes the file.
    public func finish() throws {
        guard let open = pointer else { return }
        pointer = nil
        var message = [CChar](repeating: 0, count: 256)
        guard evs_writer_close(open, &message, Int32(message.count)) != 0 else {
            throw MediaError("\(url.lastPathComponent): \(String(cString: message))")
        }
    }
}
