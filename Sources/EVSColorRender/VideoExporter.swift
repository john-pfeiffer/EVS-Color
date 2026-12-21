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
        let (naturalSize, transform, nominalRate) = try await videoTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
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

        // --- Audio: copy as-is where the container allows, otherwise re-encode to AAC ---
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in audioTracks {
            guard let format = try await track.load(.formatDescriptions).first else { continue }
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            let isAAC = asbd?.mFormatID == kAudioFormatMPEG4AAC
            let output: AVAssetReaderTrackOutput
            let input: AVAssetWriterInput
            if container == .mov || isAAC {
                output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            } else {
                let channels = min(max(Int(asbd?.mChannelsPerFrame ?? 2), 1), 2)
                let sampleRate = (asbd?.mSampleRate ?? 48000) > 0 ? (asbd?.mSampleRate ?? 48000) : 48000
                output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVNumberOfChannelsKey: channels,
                ])
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: sampleRate,
                    AVEncoderBitRateKey: channels == 1 ? 128_000 : 256_000,
                ])
            }
            output.alwaysCopiesSampleData = false
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output) && writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                audioPairs.append((output, input))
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
                    guard let sample = videoOutput.copyNextSampleBuffer() else {
                        state.videoDone = true
                        videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    do {
                        guard let pool = adaptor.pixelBufferPool else {
                            throw VideoExportError.cannotWrite("no pixel buffer pool")
                        }
                        var outBuffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
                        guard let out = outBuffer,
                              let outPlanes = cache.planes(for: out, renderTarget: true),
                              let (src, keepAlive) = cache.makeSource(from: frame, quarterTurns: turns),
                              let cb = renderer.commandQueue.makeCommandBuffer() else {
                            throw VideoExportError.cannotWrite("could not set up a frame")
                        }
                        var frameOptions = FrameOptions(settings: settings)
                        frameOptions.seed = Float(state.frameIndex % 1024)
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
                            let fraction = min(max(pts.seconds / totalSeconds, 0), 1)
                            DispatchQueue.main.async { progress(fraction) }
                        }
                    } catch {
                        state.error = error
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
                            done.videoDone = true
                            pair.1.markAsFinished()
                            group.leave()
                            return
                        }
                        if !pair.1.append(sample) {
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

/// Shared state between the export queues: the first error, and a "finished" flag
/// (one instance per track) so a track is only ever marked finished once.
private final class PumpState: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: Error?
    private var _videoDone = false
    /// Only touched from the video queue.
    var frameIndex = 0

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
