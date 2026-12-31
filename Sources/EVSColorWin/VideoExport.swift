import EVSColorCore
import EVSColorD3D
import EVSMedia
import Foundation

extension MovieWriter.Codec {
    var displayName: String {
        switch self {
        case .hevc10: return "HEVC (H.265) 10-bit"
        case .h264: return "H.264"
        case .proRes422HQ: return "Apple ProRes 422 HQ"
        }
    }

    var shortName: String {
        switch self {
        case .hevc10: return "HEVC 10-bit"
        case .h264: return "H.264"
        case .proRes422HQ: return "ProRes 422 HQ"
        }
    }

    /// As the choices stand in the export panel.
    static let offered: [MovieWriter.Codec] = [.hevc10, .h264, .proRes422HQ]
}

/// How a clip is written. The same choices as on the Mac.
struct VideoExportOptions: Equatable {
    enum Container: String, CaseIterable {
        case mov, mp4

        var fileExtension: String { rawValue }
    }

    enum Quality: String, CaseIterable {
        case medium, high, maximum

        var displayName: String { rawValue.capitalized }

        /// Bits per pixel per frame for HEVC.
        var bitsPerPixel: Double {
            switch self {
            case .medium: return 0.07
            case .high: return 0.14
            case .maximum: return 0.28
            }
        }
    }

    var codec = MovieWriter.Codec.h264
    var container = Container.mp4
    var quality = Quality.high

    /// ProRes only goes in QuickTime files.
    var effectiveContainer: Container { codec == .proRes422HQ ? .mov : container }

    func bitRate(width: Int, height: Int, frameRate: Double) -> Int {
        let fps = min(max(frameRate, 24), 120)
        let codecFactor = codec == .h264 ? 1.6 : 1.0
        return Int(Double(width * height) * fps * quality.bitsPerPixel * codecFactor)
    }
}

/// Writes a clip, graded, as a new movie.
///
/// The clip is decoded on one thread and the movie encoded on another. In between,
/// every frame is drawn with the grade on the graphics card, which is the window's
/// thread's work: `step` does one frame of it and is called again and again, so the
/// window stays in use meanwhile.
final class VideoExportJob {
    enum Outcome: Equatable {
        case finished
        case cancelled
        case failed(String)
    }

    let source: URL
    let destination: URL
    let encoder: String
    let width: Int
    let height: Int
    /// 0…1.
    private(set) var progress = 0.0
    /// How many frames the movie has so far.
    private(set) var framesWritten = 0
    /// Set once the job is over.
    private(set) var outcome: Outcome?

    private let renderer: Renderer
    private let textures: VideoTextures
    private let output: VideoOutput
    private let writer: MovieWriter
    private let info: MovieInfo
    private let settings: GradeSettings
    private let ramp: SpeedRamp?
    private let frameTime: Double
    private let rows: [Vec4]
    private let dither: Float
    private let wake: () -> Void

    // What the window's thread keeps.
    private var held: MovieFrame?
    private var heldIsUploaded = false
    private var heldWasShown = false
    private var frameIndex = 0

    // What the threads share, under `condition`.
    private let condition = NSCondition()
    private var decoded: [MovieFrame] = []
    private var decodeEnded = false
    private var planes: [(luma: [UInt8], chroma: [UInt8])] = []
    private var renderEnded = false
    private var writeEnded = false
    private var failure: String?
    private var cancelled = false

    /// How many frames wait at most between two of the threads.
    private static let ahead = 3

    init(source: URL, destination: URL, settings: GradeSettings, techLUT: CubeLUT?, lookLUT: CubeLUT?, options: VideoExportOptions,
         device: GPUDevice, wake: @escaping () -> Void) throws {
        self.source = source
        self.destination = destination
        self.settings = settings
        self.wake = wake
        let movie = try Movie(url: source)
        info = movie.info
        // The movie is written upright; encoders want even sizes.
        width = (info.displayWidth / 2) * 2
        height = (info.displayHeight / 2) * 2
        guard width >= 2, height >= 2 else { throw MediaError("\(source.lastPathComponent): the picture has no size") }
        ramp = SpeedRamp(settings.speed, duration: info.duration)
        let rate = info.rateNumerator > 0 && info.rateDenominator > 0 ? (info.rateNumerator, info.rateDenominator) : (30, 1)
        frameTime = Double(rate.1) / Double(rate.0)

        // A renderer of its own: its earlier frames and its LUTs are this movie's.
        renderer = try Renderer(device: device)
        renderer.setTechLUT(techLUT)
        renderer.setLookLUT(lookLUT)
        textures = VideoTextures(device: device)
        output = try VideoOutput(renderer: renderer, width: width, height: height)

        try? FileManager.default.removeItem(at: destination)
        let sound: (rate: Int, channels: Int)? = info.hasAudio
            ? (info.audioRate > 0 ? info.audioRate : 48000, min(max(info.audioChannels, 1), 2)) : nil
        // Windows' own encoders do not start on the window's thread. The movie is
        // opened, written and finished on the thread that encodes it; this one waits
        // for it to be open, to know how the encoder wants its frames.
        let start = Start()
        let codec = options.codec, size = (width, height)
        let bitRate = options.bitRate(width: width, height: height, frameRate: 1 / frameTime)
        let encoding = Thread {
            do {
                start.writer = try MovieWriter(url: destination, codec: codec, width: size.0, height: size.1, rateNumerator: rate.0,
                                               rateDenominator: rate.1, bitRate: bitRate, audio: sound)
            } catch {
                start.problem = error
            }
            start.opened.signal()
            guard start.writer != nil else { return }
            start.go.wait()
            start.work?()
            start.work = nil
        }
        encoding.name = "EVS Color export, writing"
        encoding.stackSize = 4 << 20
        encoding.start()
        start.opened.wait()
        guard let opened = start.writer else {
            throw start.problem ?? MediaError("\(destination.lastPathComponent): the movie could not be started")
        }
        writer = opened
        encoder = opened.encoder
        rows = opened.rows
        dither = opened.bitDepth >= 10 ? 1.0 / 1023.0 : 1.0 / 255.0

        let reader = Thread { [self] in read(movie) }
        reader.name = "EVS Color export, reading"
        reader.stackSize = 4 << 20
        reader.start()
        start.work = { [self] in write(sound: sound) }
        start.go.signal()
    }

    /// What the thread that encodes and the one that starts the job tell each other.
    private final class Start: @unchecked Sendable {
        var writer: MovieWriter?
        var problem: Error?
        var work: (() -> Void)?
        let opened = DispatchSemaphore(value: 0)
        let go = DispatchSemaphore(value: 0)
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    // MARK: - On the window's thread

    /// Does one frame's work, waiting a moment at most for the other threads. Once it
    /// returns false the job is over and `outcome` says how.
    func step() -> Bool {
        guard outcome == nil else { return false }
        condition.lock()
        if cancelled || failure != nil {
            // The writer's thread closes the file; then it is taken away.
            let over = writeEnded
            renderEnded = true
            condition.broadcast()
            if !over {
                _ = condition.wait(until: Date().addingTimeInterval(0.01))
            }
            let text = failure
            condition.unlock()
            if over {
                try? FileManager.default.removeItem(at: destination)
                outcome = text.map { .failed($0) } ?? .cancelled
            }
            return !over
        }
        if writeEnded {
            condition.unlock()
            progress = 1
            outcome = .finished
            return false
        }
        if renderEnded {
            // All frames are drawn: the last ones are still being written.
            _ = condition.wait(until: Date().addingTimeInterval(0.01))
            condition.unlock()
            return true
        }
        // The next frame of the clip, unless the one in hand is shown again.
        if held == nil {
            if decoded.isEmpty, !decodeEnded {
                _ = condition.wait(until: Date().addingTimeInterval(0.01))
            }
            if let next = decoded.first {
                decoded.removeFirst()
                held = next
                heldIsUploaded = false
                heldWasShown = false
                condition.broadcast()
            } else if decodeEnded {
                renderEnded = true
                condition.broadcast()
                condition.unlock()
                return true
            }
        }
        // Room for one more drawn frame.
        if planes.count >= VideoExportJob.ahead {
            _ = condition.wait(until: Date().addingTimeInterval(0.01))
        }
        let hasRoom = planes.count < VideoExportJob.ahead
        condition.unlock()
        guard let frame = held, hasRoom else { return true }

        do {
            // Without a change of speed every frame is written once.
            var played: Double?
            if let ramp {
                // Frame number `frameIndex` of the result shows one moment of the clip.
                // If that is past this frame, the frame has had its turn.
                let clock = Double(frameIndex) * frameTime
                let length = frame.duration > 0 ? frame.duration : frameTime
                if ramp.clipTime(forPlayed: clock) >= frame.time + length - frameTime * 0.01 {
                    if !heldWasShown, settings.echo.isOn {
                        // Left out of the result, but frames after it may echo it.
                        try renderer.keep(try upload(frame), time: frame.time, echo: settings.echo, current: frame.time)
                    }
                    held = nil
                    return true
                }
                played = clock
            }
            var options = FrameOptions(settings: settings)
            options.time = frame.time
            options.played = played
            options.ditherAmplitude = dither
            options.background = 0
            let drawn = try output.render(renderer, source: try upload(frame), options: options, rows: rows)
            condition.lock()
            planes.append(drawn)
            condition.broadcast()
            condition.unlock()
            frameIndex += 1
            framesWritten = frameIndex
            progress = min(max(frame.time / max(info.duration, 0.001), 0), 1)
            if ramp == nil {
                held = nil
            } else {
                heldWasShown = true
            }
        } catch {
            fail("\(error)")
        }
        return true
    }

    /// Puts the frame in hand onto the graphics card, once.
    private func upload(_ frame: MovieFrame) throws -> FrameSource {
        if !heldIsUploaded {
            let written = frame.luma.withUnsafeBytes { luma in
                frame.chroma.withUnsafeBytes { chroma in
                    textures.write(luma: luma, lumaRowBytes: frame.width * 2, width: frame.width, height: frame.height,
                                   chroma: chroma, chromaRowBytes: frame.chromaWidth * 4, chromaWidth: frame.chromaWidth,
                                   chromaHeight: frame.chromaHeight)
                }
            }
            guard written else { throw RendererError.resource("the frame") }
            heldIsUploaded = true
        }
        guard let source = textures.source(rows: info.rows(bitDepth: frame.bitDepth), chromaOffset: info.chromaOffset,
                                           quarterTurns: info.quarterTurns, primaries: info.primaries) else {
            throw RendererError.resource("the frame")
        }
        return source
    }

    private func fail(_ text: String) {
        condition.lock()
        failure = failure ?? text
        condition.broadcast()
        condition.unlock()
    }

    // MARK: - The reading thread

    private func read(_ movie: Movie) {
        while true {
            condition.lock()
            while decoded.count >= VideoExportJob.ahead, !cancelled, failure == nil {
                condition.wait()
            }
            let stop = cancelled || failure != nil
            condition.unlock()
            if stop {
                break
            }
            var frame: MovieFrame?
            do {
                frame = try movie.nextFrame()
            } catch {
                fail("\(error)")
                break
            }
            condition.lock()
            if let frame {
                decoded.append(frame)
            } else {
                decodeEnded = true
            }
            condition.broadcast()
            condition.unlock()
            wake()
            if frame == nil {
                break
            }
        }
    }

    // MARK: - The writing thread

    private func write(sound: (rate: Int, channels: Int)?) {
        // The sound is read from the file a second time, and changes speed with the picture.
        var played: PlayedAudio?
        if let sound, let movie = try? Movie(url: source) {
            played = PlayedAudio(movie: movie, from: 0, ramp: ramp, rate: sound.rate, channels: sound.channels)
        }
        var written = 0, soundFrames = 0
        var stopped = false
        while true {
            condition.lock()
            while planes.isEmpty, !renderEnded, !cancelled, failure == nil {
                condition.wait()
            }
            if cancelled || failure != nil {
                stopped = true
                condition.unlock()
                break
            }
            guard let next = planes.first else {
                condition.unlock()
                break
            }
            planes.removeFirst()
            condition.broadcast()
            condition.unlock()
            do {
                try next.luma.withUnsafeBytes { luma in
                    try next.chroma.withUnsafeBytes { chroma in
                        guard let lumaStart = luma.bindMemory(to: UInt16.self).baseAddress,
                              let chromaStart = chroma.bindMemory(to: UInt16.self).baseAddress else {
                            throw MediaError("an empty frame")
                        }
                        try writer.write(luma: lumaStart, lumaStride: width * 2, chroma: chromaStart, chromaStride: (width / 2) * 4)
                    }
                }
                written += 1
                // As much sound as the picture is long.
                if let played, let sound {
                    let wanted = Int((Double(written) * frameTime * Double(sound.rate)).rounded())
                    if wanted > soundFrames {
                        try writer.write(audio: played.read(frames: wanted - soundFrames))
                        soundFrames = wanted
                    }
                }
            } catch {
                fail("\(error)")
                stopped = true
                break
            }
            wake()
        }
        do {
            try writer.finish()
        } catch {
            if !stopped {
                fail("\(error)")
            }
        }
        condition.lock()
        writeEnded = true
        condition.broadcast()
        condition.unlock()
        wake()
    }
}
