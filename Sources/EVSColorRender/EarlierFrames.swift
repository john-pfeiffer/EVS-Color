import AVFoundation
import CoreMedia
import CoreVideo
import EVSColorCore

/// Reads the frames an echo needs straight from the file, for when the viewer has jumped
/// to a place in the clip whose earlier frames were never played.
public enum EarlierFrames {
    public struct Frame {
        public var time: Double
        public var buffer: CVPixelBuffer
    }

    /// The frames showing at `times`, each once, at the size the echo keeps them.
    public static func read(from asset: AVAsset, at times: [Double], frameDuration: Double) async throws -> [Frame] {
        let wanted = times.filter { $0 >= -FrameHistory.sameFrame }.sorted()
        guard let first = wanted.first, let last = wanted.last,
              let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let size = try await track.load(.naturalSize)
        try Task.checkCancellation()

        // Scaled down while decoding, or a few 5.3K frames would fill a lot of memory.
        let longest = max(size.width, size.height, 1)
        let scale = min(1, CGFloat(FrameHistory.longestSide) / longest)
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        if scale < 1 {
            settings[kCVPixelBufferWidthKey as String] = Int((size.width * scale / 2).rounded()) * 2
            settings[kCVPixelBufferHeightKey as String] = Int((size.height * scale / 2).rounded()) * 2
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { throw VideoExportError.cannotRead("unsupported video format") }
        reader.add(output)
        let start = max(first - 2 * frameDuration, 0)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 60000),
            end: CMTime(seconds: last + 0.5 * frameDuration, preferredTimescale: 60000))
        guard reader.startReading() else {
            throw VideoExportError.cannotRead(reader.error?.localizedDescription ?? "unknown error")
        }
        defer { reader.cancelReading() }

        // The frame showing at a moment is the last one that began by then.
        var found = [Frame?](repeating: nil, count: wanted.count)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite else { continue }
            for (index, moment) in wanted.enumerated() where time <= moment + FrameHistory.sameFrame {
                if found[index].map({ $0.time < time }) ?? true {
                    found[index] = Frame(time: time, buffer: buffer)
                }
            }
        }
        var frames: [Frame] = []
        for frame in found.compactMap({ $0 }) where frames.last?.time != frame.time {
            frames.append(frame)
        }
        return frames
    }
}
