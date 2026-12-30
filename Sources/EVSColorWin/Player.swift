import CEVSWin
import EVSColorCore
import EVSMedia
import Foundation

/// Plays the clip on show. Its frames are decoded ahead of time on a thread of their
/// own and its sound is played on another; the window's thread asks, whenever it is
/// woken, for the frames whose moment has come, and draws them with the grade.
///
/// The clock the picture goes by is the sound's, where the clip has sound and the PC
/// an output for it: what is seen then stays with what is heard. Otherwise it is the
/// PC's own clock.
final class Player {
    /// A frame that has come from the decoder.
    struct Arrived {
        var frame: MovieFrame
        /// False for a frame that is only kept for the echoes of the ones after it.
        var isShown: Bool
    }

    private enum Kind {
        /// From before a place that was jumped to, for its echoes.
        case earlier
        /// The frame a jump asked for.
        case target
        /// The frame after the one before it, as the clip runs.
        case next
    }

    private struct Held {
        var frame: MovieFrame
        var kind: Kind
    }

    let url: URL
    let info: MovieInfo
    /// Seconds.
    let duration: Double
    /// Wakes the window's thread. Called from other threads.
    private let wake: () -> Void

    // MARK: What the window's thread keeps

    private(set) var isPlaying = false
    /// Seconds from the start of the clip: follows playback, and leads it while the
    /// timeline is dragged.
    private(set) var time = 0.0
    /// When the frame on show began.
    private(set) var shownTime: Double?
    private var resumeAfterScrub = false
    private var isClosed = false

    // MARK: What the threads share, under `condition`

    private let condition = NSCondition()
    private var queue: [Held] = []
    private var request: (time: Double, runUp: Double)?
    /// Counts up with every jump: what was decoded for an earlier one is let go.
    private var generation = 0
    private var stepsWanted = 0
    private var playing = false
    private var ended = false
    private var closed = false
    private var problem: String?
    private var wakeAsked = false
    private var ramp: SpeedRamp?
    /// The decoder is on its way to a frame that was asked for.
    private var jumpsInHand = 0
    /// When the last frame of the clip ends, once the decoder has got there.
    private var lastFrameEnd: Double?

    /// Counts up with every start of playback.
    private var session = 0
    /// Where playback started: on the clock of what is played, and in the clip.
    private var basePlayed = 0.0
    private var baseClip = 0.0
    /// The PC's clock when playback started.
    private var clockStart = 0.0
    /// How far the sound's clock is from the PC's, once sound is coming out.
    private var soundOffset: (session: Int, seconds: Double)?
    /// The clip has no sound, or the PC no output for it.
    private var soundIsOut: Bool
    /// The clip was sent somewhere else while it played: the clock stands still until
    /// the frame from there is on show.
    private var waitsForFrame = false

    /// How many decoded frames wait at most.
    private let limit: Int

    init(url: URL, wake: @escaping () -> Void) throws {
        self.url = url
        self.wake = wake
        let video = try Movie(url: url)
        info = video.info
        duration = max(info.duration, 0)
        soundIsOut = !info.hasAudio
        // About 150 MB of frames ahead: three of the largest, a dozen of the small.
        let bytes = max(info.width * info.height * 3, 1)
        limit = min(max((150 << 20) / bytes, 3), 12)
        request = (0, 0)

        let decoder = Thread { [self] in decode(video) }
        decoder.name = "EVS Color decoder"
        decoder.stackSize = 4 << 20
        decoder.start()
        let presenter = Thread { [self] in present() }
        presenter.name = "EVS Color frames"
        presenter.start()
        if info.hasAudio {
            let sound = Thread { [self] in playSound() }
            sound.name = "EVS Color sound"
            sound.start()
        }
    }

    /// Stops the threads and lets go of the file. The player is not used after this.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        if isPlaying {
            evs_timer_fine(0)
            isPlaying = false
        }
        condition.lock()
        closed = true
        playing = false
        queue = []
        condition.broadcast()
        condition.unlock()
    }

    // MARK: - The clock

    /// How fast the clip plays where it is, and where it changes speed.
    var speedRamp: SpeedRamp? {
        get {
            condition.lock()
            defer { condition.unlock() }
            return ramp
        }
        set {
            condition.lock()
            if newValue != ramp {
                // While it plays, the clip goes on from where it is at its new speed.
                let now = playing ? clipTimeLocked() : 0
                ramp = newValue
                if playing {
                    startClockLocked(at: now)
                }
            }
            condition.broadcast()
            condition.unlock()
        }
    }

    private func startClockLocked(at clipTime: Double) {
        session += 1
        baseClip = clipTime
        basePlayed = ramp?.playedTime(forClip: clipTime) ?? clipTime
        clockStart = evs_clock_seconds()
        soundOffset = nil
    }

    /// Seconds played, on the clock of the result. Stands still until sound comes out,
    /// where the clip goes by its sound.
    private func playedLocked() -> Double {
        if waitsForFrame {
            return basePlayed
        }
        let elapsed = evs_clock_seconds() - clockStart
        if soundIsOut {
            return basePlayed + elapsed
        }
        guard let offset = soundOffset, offset.session == session else { return basePlayed }
        return basePlayed + max(elapsed + offset.seconds, 0)
    }

    private func clipTimeLocked() -> Double {
        let played = playedLocked()
        return ramp?.clipTime(forPlayed: played) ?? played
    }

    /// When a frame of the result is on screen, on the clock of what is played, while
    /// the clip changes speed somewhere; nil when it plays as it was shot. Counted in
    /// frames of the result, which effects that move by themselves go by.
    var playedFrame: Double? {
        condition.lock()
        defer { condition.unlock() }
        guard let ramp else { return nil }
        let at = playing ? clipTimeLocked() : shownTime ?? time
        let clock = ramp.playedTime(forClip: max(at, 0))
        return (clock * max(info.frameRate, 1) - 1e-6).rounded(.up)
    }

    // MARK: - Transport

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard !isPlaying, !isClosed else { return }
        if duration > 0, time >= duration - info.frameDuration {
            seek(to: 0)
        }
        isPlaying = true
        evs_timer_fine(1)
        condition.lock()
        playing = true
        stepsWanted = 0
        startClockLocked(at: time)
        // A frame that is still on its way is waited for.
        waitsForFrame = request != nil || jumpsInHand > 0
        condition.broadcast()
        condition.unlock()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        evs_timer_fine(0)
        condition.lock()
        playing = false
        waitsForFrame = false
        let jumping = request != nil || jumpsInHand > 0 || queue.contains { $0.kind != .next }
        condition.broadcast()
        condition.unlock()
        // It stops on the frame that is on show.
        if !jumping, let shownTime {
            time = shownTime
            followsFrame = true
        }
    }

    /// One frame on, or one back.
    func step(_ frames: Int) {
        guard !isClosed, frames != 0 else { return }
        pause()
        if frames > 0 {
            condition.lock()
            stepsWanted += 1
            condition.broadcast()
            condition.unlock()
        } else if let shown = shownTime, shown > 0 {
            // The frame that was on screen just before this one began.
            jump(to: max(shown - 0.0005, 0), following: true, runUp: 0)
        }
    }

    /// Goes to the frame that is on screen at a moment of the clip. Asked for again
    /// before that frame is there, the newer moment takes its place.
    func seek(to seconds: Double) {
        jump(to: seconds, following: false, runUp: 0)
    }

    private var followsFrame = false

    /// True while a frame that was asked for is not on show yet.
    var isJumping: Bool {
        condition.lock()
        defer { condition.unlock() }
        return request != nil || queue.contains { $0.kind != .next } || jumpsInHand > 0
    }

    private func jump(to seconds: Double, following: Bool, runUp: Double) {
        guard !isClosed else { return }
        let clamped = min(max(seconds, 0), max(duration, 0))
        time = clamped
        // After a step the position is that of the frame, not of the moment asked for.
        followsFrame = following
        condition.lock()
        generation += 1
        request = (clamped, runUp)
        queue = []
        stepsWanted = 0
        ended = false
        lastFrameEnd = nil
        if playing {
            startClockLocked(at: clamped)
            waitsForFrame = true
        }
        condition.broadcast()
        condition.unlock()
    }

    /// Reads the frame on show again with the frames of the `seconds` before it, for an
    /// echo that was switched on, or made longer, while the clip stands still.
    func readEarlierFrames(over seconds: Double) {
        guard !isPlaying, seconds > 0, let shownTime else { return }
        let position = time, follows = followsFrame
        // A hair into the frame, so that it is this one and not the one before.
        jump(to: shownTime + 0.0002, following: follows, runUp: seconds)
        time = position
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
        let rate = info.frameRate > 0 ? info.frameRate : 30
        let fps = max(Int(rate.rounded()), 1)
        let totalFrames = Int((max(seconds, 0) * rate).rounded())
        let frames = totalFrames % fps
        let totalSeconds = totalFrames / fps
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(two(totalSeconds / 60)):\(two(totalSeconds % 60)):\(two(frames))"
    }

    // MARK: - On the window's thread

    /// The frames whose moment has come since the last call, oldest first, and what
    /// went wrong with the file, if anything did.
    func advance() -> (frames: [Arrived], problem: String?) {
        var out: [Arrived] = []
        var reachedEnd = false
        var now: Double?
        condition.lock()
        wakeAsked = false
        let failed = problem
        problem = nil
        // What a jump asked for is shown as soon as it is there, whatever the clock says.
        while let first = queue.first, first.kind != .next {
            out.append(Arrived(frame: first.frame, isShown: first.kind == .target))
            queue.removeFirst()
            if first.kind == .target, waitsForFrame {
                // From here the clip plays on.
                waitsForFrame = false
                if playing {
                    startClockLocked(at: max(time, first.frame.time))
                }
            }
        }
        let jumping = request != nil || jumpsInHand > 0
        if playing {
            let clock = clipTimeLocked()
            now = clock
            // Of the frames whose time has come only the last is shown.
            var due: MovieFrame?
            while let first = queue.first, first.kind == .next, first.frame.time <= clock + 0.0005 {
                due = first.frame
                queue.removeFirst()
            }
            if let due {
                out.append(Arrived(frame: due, isShown: true))
            }
            if ended, queue.isEmpty, !jumping, clock >= (lastFrameEnd ?? duration) - 0.0005 {
                reachedEnd = true
            }
        } else {
            while stepsWanted > 0, let first = queue.first, first.kind == .next {
                out.append(Arrived(frame: first.frame, isShown: true))
                queue.removeFirst()
                stepsWanted -= 1
                followsFrame = true
            }
            if ended, queue.isEmpty {
                stepsWanted = 0
            }
        }
        condition.broadcast()
        condition.unlock()

        if let last = out.last(where: { $0.isShown }) {
            shownTime = last.frame.time
        }
        if isPlaying, let now {
            time = min(max(now, 0), max(duration, 0))
        } else if !isPlaying, !jumping, followsFrame, let shownTime {
            time = shownTime
        }
        if reachedEnd {
            pause()
            time = duration
        }
        return (out, failed)
    }

    // MARK: - The decoder's thread

    private func decode(_ movie: Movie) {
        condition.lock()
        while !closed {
            if let asked = request {
                request = nil
                let mine = generation
                queue = []
                ended = false
                jumpsInHand += 1
                condition.unlock()
                deliver(movie, asked.time, runUp: asked.runUp, generation: mine)
                condition.lock()
                jumpsInHand -= 1
                continue
            }
            let waiting = queue.filter { $0.kind == .next }.count
            let wanted = playing ? limit : min(stepsWanted, limit)
            guard !ended, waiting < wanted else {
                condition.wait()
                continue
            }
            let mine = generation
            let stepping = !playing
            condition.unlock()
            var frame: MovieFrame?
            var failure: String?
            do {
                frame = try movie.nextFrame()
            } catch {
                failure = "\(error)"
            }
            condition.lock()
            guard mine == generation, !closed else { continue }
            if let frame {
                queue.append(Held(frame: frame, kind: .next))
                lastFrameEnd = frame.time + frame.duration
            } else {
                ended = true
                problem = failure ?? problem
            }
            condition.broadcast()
            if stepping || frame == nil {
                askWakeLocked()
            }
        }
        condition.unlock()
    }

    /// Whether a jump is still the one that is wanted.
    private func isCurrent(_ mine: Int) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return mine == generation && !closed
    }

    /// Hands a frame over, once there is room for it. False when the jump it belongs
    /// to has been overtaken by another.
    private func hand(_ frame: MovieFrame, _ kind: Kind, generation mine: Int) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while mine == generation, !closed, queue.count >= limit {
            condition.wait()
        }
        guard mine == generation, !closed else { return false }
        queue.append(Held(frame: frame, kind: kind))
        lastFrameEnd = frame.time + frame.duration
        condition.broadcast()
        askWakeLocked()
        return true
    }

    /// Goes to a moment of the clip and hands over the frame that is on screen then,
    /// after the frames of the `runUp` seconds before it.
    private func deliver(_ movie: Movie, _ time: Double, runUp: Double, generation mine: Int) {
        do {
            var held: MovieFrame?
            if runUp > 0, time > 0 {
                movie.seek(to: max(time - runUp, 0))
                while isCurrent(mine), let frame = try movie.nextFrame() {
                    if let before = held, !hand(before, .earlier, generation: mine) {
                        return
                    }
                    held = frame
                    if frame.time + frame.duration > time + 1e-6 {
                        break
                    }
                }
            } else {
                movie.seek(to: time)
                held = try movie.nextFrame()
            }
            // Past the last frame: the last one there is.
            var back = 0.25
            while held == nil, time > 0, isCurrent(mine) {
                movie.seek(to: max(time - back, 0))
                while let frame = try movie.nextFrame() {
                    held = frame
                }
                if time - back <= 0 {
                    break
                }
                back *= 2
            }
            guard isCurrent(mine) else { return }
            if let target = held {
                _ = hand(target, .target, generation: mine)
            } else {
                finish(mine, saying: "The file has no frame that can be shown.")
            }
        } catch {
            finish(mine, saying: "\(error)")
        }
    }

    private func finish(_ mine: Int, saying text: String) {
        condition.lock()
        if mine == generation, !closed {
            ended = true
            problem = text
            // Nothing is coming that the clock could wait for.
            waitsForFrame = false
            condition.broadcast()
            askWakeLocked()
        }
        condition.unlock()
    }

    /// Asks the window's thread to come for its frames, unless it has been asked and
    /// has not come yet. Called with the lock held; the lock is let go for the call.
    private func askWakeLocked() {
        guard !wakeAsked else { return }
        wakeAsked = true
        condition.unlock()
        wake()
        condition.lock()
    }

    // MARK: - The thread that keeps time

    /// While the clip plays, wakes the window's thread whenever the next frame is due.
    private func present() {
        condition.lock()
        while !closed {
            guard playing else {
                condition.wait()
                continue
            }
            if wakeAsked {
                // The window has not come yet: no use asking again.
                _ = condition.wait(until: Date().addingTimeInterval(0.004))
                continue
            }
            var wait = 0.01
            if waitsForFrame {
                // The decoder says when the frame is there.
                condition.wait()
                continue
            }
            if let first = queue.first {
                if first.kind == .next {
                    let due = ramp?.playedTime(forClip: first.frame.time) ?? first.frame.time
                    wait = due - playedLocked()
                } else {
                    wait = 0
                }
            } else if ended {
                // So that the window sees the clip end.
                wait = (lastFrameEnd.map { ramp?.playedTime(forClip: $0) ?? $0 } ?? playedLocked()) - playedLocked()
            }
            if ramp != nil {
                // Where the clip is slowed down a frame is drawn anew for every frame of
                // the result, so that grain and dust keep moving.
                let rate = max(info.frameRate, 1), played = playedLocked()
                let next = ((played * rate).rounded(.down) + 1) / rate
                wait = min(wait, next - played)
            }
            if wait <= 0.0005 {
                askWakeLocked()
                _ = condition.wait(until: Date().addingTimeInterval(0.002))
            } else {
                _ = condition.wait(until: Date().addingTimeInterval(min(wait, 0.01)))
            }
        }
        condition.unlock()
    }

    // MARK: - The sound's thread

    private static let soundRate = 48000
    private static let soundChannels = 2

    private func soundIsGone() {
        condition.lock()
        if !soundIsOut {
            soundIsOut = true
            // From here on the PC's own clock, from where the clip is.
            if playing {
                let now = clipTimeLocked()
                startClockLocked(at: now)
            }
        }
        condition.broadcast()
        condition.unlock()
    }

    private func playSound() {
        guard let movie = try? Movie(url: url) else {
            soundIsGone()
            return
        }
        var message = [CChar](repeating: 0, count: 256)
        guard let output = evs_audio_open(Int32(Player.soundRate), Int32(Player.soundChannels), &message, Int32(message.count)) else {
            soundIsGone()
            return
        }
        defer { evs_audio_close(output) }

        condition.lock()
        while !closed {
            guard playing, !soundIsOut, !waitsForFrame else {
                if soundIsOut {
                    break
                }
                condition.wait()
                continue
            }
            let mine = session
            let from = baseClip, speed = ramp, began = clockStart
            condition.unlock()

            let source = PlayedAudio(movie: movie, from: from, ramp: speed, rate: Player.soundRate, channels: Player.soundChannels)
            func fill() {
                let room = Int(evs_audio_room(output))
                if room > 0 {
                    let samples = source.read(frames: room)
                    _ = evs_audio_write(output, samples, Int32(room))
                }
            }
            fill()
            var alive = evs_audio_start(output) != 0
            var offset: Double?
            let started = evs_clock_seconds()
            while alive {
                condition.lock()
                let goesOn = playing && session == mine && !closed
                condition.unlock()
                guard goesOn else { break }
                fill()
                let played = evs_audio_played(output)
                let now = evs_clock_seconds()
                if played < 0 {
                    alive = false
                } else if played > 0 {
                    // The PC's clock is the smooth one; it is nudged towards the sound's,
                    // which is the one that is heard.
                    let measured = played - (now - began)
                    offset = offset.map { $0 + (measured - $0) * 0.1 } ?? measured
                    condition.lock()
                    if session == mine {
                        soundOffset = (mine, offset ?? measured)
                    }
                    condition.unlock()
                } else if now - started > 1.5 {
                    // Nothing comes out of this output.
                    alive = false
                }
                Thread.sleep(forTimeInterval: 0.008)
            }
            evs_audio_stop(output)
            if !alive {
                soundIsGone()
            }
            condition.lock()
        }
        condition.unlock()
    }
}
