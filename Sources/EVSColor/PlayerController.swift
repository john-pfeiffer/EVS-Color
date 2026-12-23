import AVFoundation
import Combine
import CoreVideo
import EVSColorCore
import EVSColorRender

/// Plays the selected clip. Decoded frames are not drawn by AVFoundation: the viewer
/// pulls them from `videoOutput` and grades them itself.
@MainActor
final class PlayerController: ObservableObject {
    @Published private(set) var isLoaded = false
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var frameRate: Double = 30
    /// Seconds from the start; follows playback and leads it while scrubbing.
    @Published private(set) var currentTime: Double = 0

    let player = AVPlayer()
    private(set) var videoOutput: AVPlayerItemVideoOutput?
    /// Clockwise quarter turns needed to show the stored frames upright.
    private(set) var quarterTurns = 0

    /// The clip being played.
    var asset: AVAsset? {
        player.currentItem?.asset
    }

    /// Slow or fast motion over a stretch of the clip, or nil to play it as it was shot.
    var speedRamp: SpeedRamp? {
        didSet {
            if speedRamp != oldValue {
                followSpeed()
            }
        }
    }

    private var timeObserver: Any?
    private var rateObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isSeeking = false
    private var pendingSeek: CMTime?
    private var resumeAfterScrub = false

    init() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                self?.playbackTimeChanged(seconds)
            }
        }
        // More often than the time is shown, so that a change of speed comes on smoothly.
        rateObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.followSpeed()
            }
        }
    }

    /// How fast the clip plays where it is now.
    private var wantedRate: Float {
        guard let ramp = speedRamp else { return 1 }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return 1 }
        // In steps of a twenty-fourth of a stop, which the ear takes for a glide: every
        // new rate makes the player catch its breath.
        let stops: Double = (log2(ramp.speed(at: seconds)) * 24).rounded() / 24
        return Float(pow(2, stops))
    }

    /// Keeps the speed of playback to the ramp as the clip runs through it.
    private func followSpeed() {
        // Only while it is running: at its end the clip has stopped by itself.
        guard isPlaying, player.rate != 0 else { return }
        let rate = wantedRate
        if abs(player.rate - rate) > 0.001 {
            player.rate = rate
        }
    }

    private func playbackTimeChanged(_ seconds: Double) {
        guard isLoaded, !isSeeking, pendingSeek == nil, seconds.isFinite else { return }
        currentTime = min(max(seconds, 0), duration)
    }

    // MARK: Loading

    func load(url: URL) async throws {
        unload()
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.noVideoTrack
        }
        let (transform, rate, formats) = try await track.load(.preferredTransform, .nominalFrameRate, .formatDescriptions)
        let length = try await asset.load(.duration)

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: PlayerController.outputPixelFormat(for: formats.first),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        let item = AVPlayerItem(asset: asset)
        // Slowed down, the sound drops in pitch as a tape would: what the export writes.
        item.audioTimePitchAlgorithm = .varispeed
        item.add(output)
        player.replaceCurrentItem(with: item)

        videoOutput = output
        quarterTurns = VideoGeometry.quarterTurns(for: transform)
        frameRate = rate > 0 ? Double(rate) : 30
        duration = length.seconds.isFinite ? max(length.seconds, 0) : 0
        currentTime = 0
        isLoaded = true
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isPlaying = false
            }
        }
    }

    func unload() {
        player.pause()
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
        videoOutput = nil
        speedRamp = nil
        isLoaded = false
        isPlaying = false
        isSeeking = false
        pendingSeek = nil
        duration = 0
        currentTime = 0
    }

    /// The decoder output that matches the file: its own bit depth and range, so frames
    /// reach the GPU without a conversion pass. Log footage needs all ten bits.
    static func outputPixelFormat(for description: CMFormatDescription?) -> OSType {
        guard let description else { return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange }
        let extensions = (CMFormatDescriptionGetExtensions(description) as? [String: Any]) ?? [:]
        let fullRange = (extensions[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool) ?? false
        var bits = (extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int) ?? 0
        if bits == 0 {
            // Unknown depth: only H.264 and JPEG are assumed to be 8-bit.
            let codec = CMFormatDescriptionGetMediaSubType(description)
            bits = (codec == kCMVideoCodecType_H264 || codec == kCMVideoCodecType_JPEG) ? 8 : 10
        }
        if bits > 8 {
            return fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    // MARK: Transport

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard isLoaded else { return }
        if duration > 0, currentTime >= duration - 1 / frameRate {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = 0
        }
        isPlaying = true
        player.rate = wantedRate
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func step(_ frames: Int) {
        guard isLoaded, let item = player.currentItem else { return }
        pause()
        item.step(byCount: frames)
        let seconds = item.currentTime().seconds
        if seconds.isFinite {
            currentTime = min(max(seconds, 0), duration)
        }
    }

    /// Frame-accurate seek. Requests made while one is in flight are coalesced, so
    /// dragging the scrubber always chases the latest position instead of queueing.
    func seek(to seconds: Double) {
        guard isLoaded else { return }
        let clamped = min(max(seconds, 0), duration)
        currentTime = clamped
        pendingSeek = CMTime(seconds: clamped, preferredTimescale: 6000)
        if !isSeeking {
            performPendingSeek()
        }
    }

    private func performPendingSeek() {
        guard let target = pendingSeek else { return }
        pendingSeek = nil
        isSeeking = true
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeeking = false
                self.performPendingSeek()
            }
        }
    }

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
    }

    func endScrub() {
        if resumeAfterScrub {
            play()
        }
        resumeAfterScrub = false
    }

    func timecode(_ seconds: Double) -> String {
        let fps = max(Int(frameRate.rounded()), 1)
        let totalFrames = Int((max(seconds, 0) * frameRate).rounded())
        let frames = totalFrames % fps
        let totalSeconds = totalFrames / fps
        return String(format: "%02d:%02d:%02d", totalSeconds / 60, totalSeconds % 60, frames)
    }
}
