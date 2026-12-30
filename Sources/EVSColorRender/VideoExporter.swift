import AVFoundation
import CoreMedia
import CoreVideo
import EVSColorCore
import Foundation
import Metal
import VideoToolbox

public struct VideoExportOptions: Equatable {
    public enum Codec: String, CaseIterable, Identifiable, Codable {
        case hevc10
        case h264
        case proRes422HQ

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .hevc10: return "HEVC (H.265) 10-bit"
            case .h264: return "H.264"
            case .proRes422HQ: return "Apple ProRes 422 HQ"
            }
        }

        var isTenBit: Bool { self != .h264 }
        var codecType: AVVideoCodecType {
            switch self {
            case .hevc10: return .hevc
            case .h264: return .h264
            case .proRes422HQ: return .proRes422HQ
            }
        }
    }

    public enum Container: String, CaseIterable, Identifiable, Codable {
        case mov, mp4

        public var id: String { rawValue }
        public var fileExtension: String { rawValue }
    }

    public enum Quality: String, CaseIterable, Identifiable, Codable {
        case medium, high, maximum

        public var id: String { rawValue }
        public var displayName: String { rawValue.capitalized }

        /// Bits per pixel per frame for HEVC.
        var bitsPerPixel: Double {
            switch self {
            case .medium: return 0.07
            case .high: return 0.14
            case .maximum: return 0.28
            }
        }
    }

    public var codec: Codec = .hevc10
    public var container: Container = .mov
    public var quality: Quality = .high

    public init() {}

    /// ProRes only goes in QuickTime files.
    public var effectiveContainer: Container { codec == .proRes422HQ ? .mov : container }

    public func bitRate(width: Int, height: Int, frameRate: Double) -> Int {
        let fps = min(max(frameRate, 24), 120)
        let codecFactor = codec == .h264 ? 1.6 : 1.0
        return Int(Double(width * height) * fps * quality.bitsPerPixel * codecFactor)
    }
}

public enum VideoExportError: Error, LocalizedError {
    case noVideoTrack
    case cannotRead(String)
    case cannotWrite(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "The file has no video track."
        case .cannotRead(let m): return "The video could not be read: \(m)"
        case .cannotWrite(let m): return "The video could not be written: \(m)"
        case .cancelled: return "The export was cancelled."
        }
    }
}

/// Renders a whole clip through the grade: decode → Metal → encode, audio passed along.
///
/// A clip with a change of speed is written at its own frame rate: where it is slowed
/// down its frames are shown more than once, and where it is sped up some are left out.
/// Its sound is slowed down and sped up with it, and written again.
public final class VideoExporter {
    private let lock = NSLock()
    private var cancelRequested = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelRequested = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelRequested
    }

    /// `progress` is called on the main queue with 0…1.
    public func export(source: URL, destination: URL, settings: GradeSettings, techLUT: CubeLUT?, lookLUT: CubeLUT?,
                       options: VideoExportOptions, progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.noVideoTrack
        }
        let (naturalSize, transform, nominalRate, shortestFrame) = try await videoTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration)
        let duration = try await asset.load(.duration)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let turns = VideoGeometry.quarterTurns(for: transform)
        let storedW = Int(naturalSize.width.rounded()), storedH = Int(naturalSize.height.rounded())
        // The output is written upright; encoders want even dimensions.
        let outW = ((turns % 2 == 1 ? storedH : storedW) / 2) * 2
        let outH = ((turns % 2 == 1 ? storedW : storedH) / 2) * 2
        guard outW >= 2, outH >= 2 else { throw VideoExportError.cannotRead("empty frame size") }

        let renderer = try Renderer()
        renderer.setTechLUT(techLUT)
        renderer.setLookLUT(lookLUT)
        let cache = try PixelBufferTextureCache(device: renderer.device)
        let rgbTarget = try renderer.makeOutputTexture(width: outW, height: outH)

        // --- Reader ---------------------------------------------------------------
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw VideoExportError.cannotRead(error.localizedDescription)
        }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw VideoExportError.cannotRead("unsupported video format") }
        reader.add(videoOutput)

        // --- Writer ---------------------------------------------------------------
        try? FileManager.default.removeItem(at: destination)
        let container = options.effectiveContainer
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destination, fileType: container == .mov ? .mov : .mp4)
        } catch {
            throw VideoExportError.cannotWrite(error.localizedDescription)
        }

        let tenBit = options.codec.isTenBit
        let outPixelFormat = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: options.codec.codecType,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let frameRate = Double(nominalRate > 0 ? nominalRate : 30)
        switch options.codec {
        case .hevc10:
            videoSettings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: options.bitRate(width: outW, height: outH, frameRate: frameRate),
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: frameRate,
            ] as [String: Any]
        case .h264:
            videoSettings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: options.bitRate(width: outW, height: outH, frameRate: frameRate),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: frameRate,
            ] as [String: Any]
        case .proRes422HQ:
            break
        }
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw VideoExportError.cannotWrite("this Mac cannot encode \(options.codec.displayName) at \(outW)×\(outH)")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: outPixelFormat,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        guard writer.canAdd(videoInput) else { throw VideoExportError.cannotWrite("video track rejected") }
        writer.add(videoInput)

        // A change of speed, if the clip has one. The frames of the result are then evenly
        // spaced at the clip's own rate.
        let ramp = SpeedRamp(settings.speed, duration: duration.seconds)
        let frameTime = shortestFrame.isValid && shortestFrame.seconds > 0
            && abs(shortestFrame.seconds * frameRate - 1) < 0.02
            ? shortestFrame : CMTime(seconds: 1 / frameRate, preferredTimescale: 60000)

        // --- Audio: copy as-is where the container allows, otherwise re-encode to AAC ---
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput, AudioRetimer?)] = []
        for track in audioTracks {
            guard let format = try await track.load(.formatDescriptions).first else { continue }
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            let isAAC = asbd?.mFormatID == kAudioFormatMPEG4AAC
            let channels = min(max(Int(asbd?.mChannelsPerFrame ?? 2), 1), 2)
            let sampleRate = (asbd?.mSampleRate ?? 48000) > 0 ? (asbd?.mSampleRate ?? 48000) : 48000
            let aac: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: sampleRate,
                AVEncoderBitRateKey: channels == 1 ? 128_000 : 256_000,
            ]
            let output: AVAssetReaderTrackOutput
            let input: AVAssetWriterInput
            var retimer: AudioRetimer?
            if let ramp {
                // The sound changes speed with the picture, so it is decoded, stretched
                // and written again: uncompressed where it was and the file can hold that.
                output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ])
                let depth = Int(asbd?.mBitsPerChannel ?? 16)
                let uncompressed: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: depth == 24 || depth == 32 ? depth : 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                let keepsPCM = container == .mov && asbd?.mFormatID == kAudioFormatLinearPCM
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: keepsPCM ? uncompressed : aac)
                retimer = try AudioRetimer(ramp: ramp, sampleRate: sampleRate, channels: channels)
            } else if container == .mov || isAAC {
                output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            } else {
                output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVNumberOfChannelsKey: channels,
                ])
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: aac)
            }
            output.alwaysCopiesSampleData = false
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output) && writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                audioPairs.append((output, input, retimer))
            }
        }

        guard reader.startReading() else {
            throw VideoExportError.cannotRead(reader.error?.localizedDescription ?? "unknown error")
        }
        guard writer.startWriting() else {
            throw VideoExportError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
        writer.startSession(atSourceTime: .zero)

        let toRows = YCbCr.fromRGBRows(matrix: .bt709, bitDepth: tenBit ? 10 : 8, containerBits: tenBit ? 16 : 8, fullRange: false)
        let totalSeconds = max(duration.seconds, 0.001)
        let state = PumpState()

        // --- Pump -------------------------------------------------------------------
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()

            group.enter()
            let videoQueue = DispatchQueue(label: "evs.export.video")
            videoInput.requestMediaDataWhenReady(on: videoQueue) { [self] in
                if state.videoDone { return }
                while videoInput.isReadyForMoreMediaData {
                    if isCancelled || state.error != nil {
                        state.videoDone = true
                        videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    // The next frame of the clip, unless the one in hand is shown again.
                    if state.held == nil {
                        guard let sample = videoOutput.copyNextSampleBuffer() else {
                            state.videoDone = true
                            videoInput.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
                        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                        let length = CMSampleBufferGetDuration(sample).seconds
                        state.held = HeldFrame(
                            buffer: frame, pts: pts,
                            end: pts.seconds + (length.isFinite && length > 0 ? length : frameTime.seconds))
                    }
                    guard let held = state.held else { continue }
                    // Without a change of speed every frame is written once, at its own time.
                    var pts = held.pts
                    var played: Double?
                    if let ramp {
                        // Frame number `frameIndex` of the result shows one moment of the
                        // clip. If that is past this frame, the frame has had its turn.
                        let clock = Double(state.frameIndex) * frameTime.seconds
                        if ramp.clipTime(forPlayed: clock) >= held.end - frameTime.seconds * 0.01 {
                            if !held.shown, settings.echo.isOn {
                                // Left out of the result, but frames after it may echo it.
                                if let (src, keepAlive) = cache.makeSource(from: held.buffer, quarterTurns: turns),
                                   let cb = renderer.commandQueue.makeCommandBuffer() {
                                    _ = try? renderer.keep(src, time: held.pts.seconds, echo: settings.echo, current: held.pts.seconds, commandBuffer: cb)
                                    cb.commit()
                                    cb.waitUntilCompleted()
                                    withExtendedLifetime(keepAlive) {}
                                }
                            }
                            state.held = nil
                            continue
                        }
                        pts = CMTimeMultiply(frameTime, multiplier: Int32(state.frameIndex))
                        played = clock
                    }
                    do {
                        guard let pool = adaptor.pixelBufferPool else {
                            throw VideoExportError.cannotWrite("no pixel buffer pool")
                        }
                        var outBuffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
                        guard let out = outBuffer,
                              let outPlanes = cache.planes(for: out, renderTarget: true),
                              let (src, keepAlive) = cache.makeSource(from: held.buffer, quarterTurns: turns),
                              let cb = renderer.commandQueue.makeCommandBuffer() else {
                            throw VideoExportError.cannotWrite("could not set up a frame")
                        }
                        var frameOptions = FrameOptions(settings: settings)
                        frameOptions.time = held.pts.seconds
                        frameOptions.played = played
                        frameOptions.ditherAmplitude = tenBit ? 1.0 / 1023.0 : 1.0 / 255.0
                        frameOptions.background = 0
                        // Fill the output exactly, even if rounding to even sizes trimmed a pixel.
                        let view = ViewTransform(scale: Double(outW) / Double(max(src.displayWidth, 1)), originX: 0, originY: 0)
                        try renderer.encode(commandBuffer: cb, source: src, options: frameOptions, view: view, target: rgbTarget)
                        try renderer.encodeYCbCr(commandBuffer: cb, rgb: rgbTarget, luma: outPlanes.luma, chroma: outPlanes.chroma, rows: toRows)
                        cb.commit()
                        cb.waitUntilCompleted()
                        withExtendedLifetime((keepAlive, outPlanes)) {}
                        if let e = cb.error { throw VideoExportError.cannotWrite(e.localizedDescription) }
                        PixelBufferTextureCache.tagRec709(out)
                        if !adaptor.append(out, withPresentationTime: pts) {
                            throw VideoExportError.cannotWrite(writer.error?.localizedDescription ?? "frame rejected")
                        }
                        state.frameIndex += 1
                        if state.frameIndex % 4 == 0 {
                            let fraction = min(max(held.pts.seconds / totalSeconds, 0), 1)
                            DispatchQueue.main.async { progress(fraction) }
                        }
                    } catch {
                        state.error = error
                    }
                    if ramp == nil {
                        state.held = nil
                    } else {
                        state.held?.shown = true
                    }
                }
            }

            for (index, pair) in audioPairs.enumerated() {
                group.enter()
                let queue = DispatchQueue(label: "evs.export.audio.\(index)")
                let done = PumpState()
                pair.1.requestMediaDataWhenReady(on: queue) { [self] in
                    if done.videoDone { return }
                    while pair.1.isReadyForMoreMediaData {
                        if isCancelled || state.error != nil {
                            done.videoDone = true
                            pair.1.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let sample = pair.0.copyNextSampleBuffer() else {
                            // What a change of speed still holds of the sound's end.
                            if let last = try? pair.2?.finish(), !pair.1.append(last) {
                                state.error = VideoExportError.cannotWrite(writer.error?.localizedDescription ?? "audio rejected")
                            }
                            done.videoDone = true
                            pair.1.markAsFinished()
                            group.leave()
                            return
                        }
                        var next: CMSampleBuffer? = sample
                        if let retimer = pair.2 {
                            do {
                                next = try retimer.process(sample)
                            } catch {
                                state.error = error
                                continue
                            }
                        }
                        if let next, !pair.1.append(next) {
                            state.error = VideoExportError.cannotWrite(writer.error?.localizedDescription ?? "audio rejected")
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue.global()) {
                continuation.resume()
            }
        }

        cache.flush()
        if isCancelled || state.error != nil {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            if let error = state.error { throw error }
            throw VideoExportError.cancelled
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw VideoExportError.cannotRead(reader.error?.localizedDescription ?? "unknown error")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            throw VideoExportError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
        DispatchQueue.main.async { progress(1) }
    }
}

/// A frame of the clip that is being written, once or more than once.
private struct HeldFrame {
    var buffer: CVPixelBuffer
    var pts: CMTime
    /// When the frame after it begins, in seconds of the clip.
    var end: Double
    var shown = false
}

/// Stretches a track's sound with a change of speed. It takes the decoded sound as
/// 32-bit floating point, channels interleaved, and hands it on in the same form.
private final class AudioRetimer {
    private var resampler: SpeedResampler
    private let format: CMAudioFormatDescription
    private let sampleRate: Double
    private let channels: Int
    private var written = 0
    private var started = false

    init(ramp: SpeedRamp, sampleRate: Double, channels: Int) throws {
        self.sampleRate = sampleRate
        self.channels = channels
        resampler = SpeedResampler(ramp: ramp, sampleRate: sampleRate, channels: channels)
        let frameBytes = UInt32(channels * MemoryLayout<Float>.size)
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var made: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &made) == noErr,
            let made else {
            throw VideoExportError.cannotWrite("audio format")
        }
        format = made
    }

    /// The next piece of the track's sound in, and what can be written of the result so
    /// far out: nil when that is nothing yet.
    func process(_ sample: CMSampleBuffer) throws -> CMSampleBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var input = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
        guard !input.isEmpty else { return nil }
        let status = input.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: raw.baseAddress!)
        }
        guard status == noErr else { throw VideoExportError.cannotRead("audio") }
        if !started {
            started = true
            // Sound that starts after the picture does starts as late in the result, and
            // sound from before the picture is left out.
            let begins = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let lead = begins.isFinite ? Int((begins * sampleRate).rounded()) : 0
            if lead > 0, Double(lead) < sampleRate * 600 {
                input.insert(contentsOf: [Float](repeating: 0, count: lead * channels), at: 0)
            } else if lead < 0 {
                input.removeFirst(min(-lead * channels, input.count))
            }
        }
        return try buffer(resampler.process(input))
    }

    /// What is left once the track has ended.
    func finish() throws -> CMSampleBuffer? {
        try buffer(resampler.finish())
    }

    private func buffer(_ samples: [Float]) throws -> CMSampleBuffer? {
        let frames = samples.count / channels
        guard frames > 0 else { return nil }
        let byteCount = frames * channels * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block else {
            throw VideoExportError.cannotWrite("audio block")
        }
        let status = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard status == noErr else { throw VideoExportError.cannotWrite("audio copy") }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(sampleRate.rounded())),
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
            let sample else {
            throw VideoExportError.cannotWrite("audio buffer")
        }
        written += frames
        return sample
    }
}

/// Shared state between the export queues: the first error, and a "finished" flag
/// (one instance per track) so a track is only ever marked finished once.
private final class PumpState: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: Error?
    private var _videoDone = false
    /// Only touched from the video queue.
    var frameIndex = 0
    /// The frame of the clip that is being written. Only touched from the video queue.
    var held: HeldFrame?

    var error: Error? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _error
        }
        set {
            lock.lock()
            if _error == nil { _error = newValue }
            lock.unlock()
        }
    }

    var videoDone: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _videoDone
        }
        set {
            lock.lock()
            _videoDone = newValue
            lock.unlock()
        }
    }
}
