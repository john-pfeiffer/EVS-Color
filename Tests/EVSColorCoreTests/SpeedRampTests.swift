import XCTest
@testable import EVSColorCore

final class SpeedRampTests: XCTestCase {
    private func settings(_ shape: SpeedShape = .sine, stops: Double = -1, start: Double = 2, end: Double = 6,
                          _ more: (inout SpeedSettings) -> Void = { _ in }) -> SpeedSettings {
        var s = SpeedSettings()
        s.enabled = true
        s.shape = shape
        s.stops = stops
        s.start = start
        s.end = end
        more(&s)
        return s
    }

    /// The whole stretch at the new speed, with no ramps.
    private func held(stops: Double, start: Double = 2, end: Double = 6) -> SpeedSettings {
        settings(.custom, stops: stops, start: start, end: end) {
            $0.rampIn = 0
            $0.rampOut = 0
        }
    }

    func testNothingToDoMeansNoRamp() {
        XCTAssertNil(SpeedRamp(SpeedSettings(), duration: 10), "off to begin with")
        XCTAssertNil(SpeedRamp(settings(stops: 0), duration: 10))
        XCTAssertNil(SpeedRamp(settings(start: 4, end: 4), duration: 10))
        XCTAssertNil(SpeedRamp(settings(start: 5, end: 3), duration: 10))
        XCTAssertNil(SpeedRamp(settings(start: 12, end: 15), duration: 10), "markers past the end of the clip")
        XCTAssertNil(SpeedRamp(settings(), duration: 0))
        XCTAssertNotNil(SpeedRamp(settings(), duration: 10))
        // Markers left over from a longer clip are brought in.
        let ramp = SpeedRamp(settings(start: -1, end: 50), duration: 10)
        XCTAssertEqual(ramp?.start, 0)
        XCTAssertEqual(ramp?.end, 10)
    }

    func testShapes() {
        let sine = settings(.sine)
        XCTAssertEqual(sine.weight(0), 0, accuracy: 1e-12)
        XCTAssertEqual(sine.weight(0.5), 1, accuracy: 1e-12)
        XCTAssertEqual(sine.weight(1), 0, accuracy: 1e-12)
        XCTAssertEqual(sine.weight(0.25), sine.weight(0.75), accuracy: 1e-12)
        let saw = settings(.saw)
        XCTAssertEqual(saw.weight(0), 0)
        XCTAssertEqual(saw.weight(0.3), 0.3)
        XCTAssertEqual(saw.weight(1), 1)
        let custom = settings(.custom) {
            $0.rampIn = 20
            $0.rampOut = 40
            $0.easing = 0
        }
        XCTAssertEqual(custom.weight(0.1), 0.5, accuracy: 1e-12)
        XCTAssertEqual(custom.weight(0.2), 1, accuracy: 1e-12)
        XCTAssertEqual(custom.weight(0.5), 1)
        XCTAssertEqual(custom.weight(0.8), 0.5, accuracy: 1e-12)
        var eased = custom
        eased.easing = 100
        XCTAssertEqual(eased.weight(0.1), 0.5, accuracy: 1e-12, "the middle of a ramp is its middle either way")
        XCTAssertLessThan(eased.weight(0.05), custom.weight(0.05), "but it starts more gently")
        // Ramps too long for the stretch share it.
        var long = custom
        long.rampIn = 100
        long.rampOut = 100
        XCTAssertEqual(long.weight(0.5), 1, accuracy: 1e-12)
        XCTAssertEqual(long.weight(0.25), 0.5, accuracy: 1e-12)
        for s in [sine, saw, custom, eased, long, held(stops: 1)] {
            XCTAssertEqual(s.weight(-0.1), 0)
            XCTAssertEqual(s.weight(1.1), 0)
            for i in 0...100 {
                let w = s.weight(Double(i) / 100)
                XCTAssertTrue(w >= 0 && w <= 1)
            }
        }
    }

    func testSpeedAtAMoment() {
        let ramp = SpeedRamp(settings(.sine, stops: -2), duration: 10)!
        XCTAssertEqual(ramp.speed(at: 1), 1)
        XCTAssertEqual(ramp.speed(at: 2), 1, accuracy: 1e-12)
        XCTAssertEqual(ramp.speed(at: 4), 0.25, accuracy: 1e-12, "the middle of the stretch")
        XCTAssertEqual(ramp.speed(at: 3), 0.5, accuracy: 1e-12, "halfway there, in stops")
        XCTAssertEqual(ramp.speed(at: 6), 1)
        XCTAssertEqual(ramp.speed(at: 9), 1)
        XCTAssertEqual(SpeedRamp(settings(.saw, stops: 3), duration: 10)!.speed(at: 5.999), 8, accuracy: 0.02)
        XCTAssertEqual(settings(stops: 9).factor, 8, "never more than the range")
    }

    func testHowLongItTakes() {
        let slow = SpeedRamp(held(stops: -1), duration: 10)!
        XCTAssertEqual(slow.playedStretch, 8, accuracy: 1e-9, "four seconds at half speed")
        XCTAssertEqual(slow.playedDuration, 14, accuracy: 1e-9)
        let fast = SpeedRamp(held(stops: 2), duration: 10)!
        XCTAssertEqual(fast.playedDuration, 7, accuracy: 1e-9)
        // A saw to double speed: the time is the integral of 2^-x.
        let saw = SpeedRamp(settings(.saw, stops: 1), duration: 10)!
        XCTAssertEqual(saw.playedStretch, 4 * 0.5 / log(2), accuracy: 1e-6)
        // A sine slows down as much on the way in as on the way out.
        let sine = SpeedRamp(settings(.sine, stops: -1.5), duration: 10)!
        XCTAssertEqual(sine.playedTime(forClip: 4) - 2, sine.playedStretch / 2, accuracy: 1e-9)
        XCTAssertGreaterThan(sine.playedDuration, 10)
    }

    func testTheTwoClocksAgree() {
        for s in [settings(.sine, stops: -2), settings(.sine, stops: 3), settings(.saw, stops: -3), settings(.saw, stops: 1.3),
                  held(stops: -1), held(stops: 2.5), settings(.custom, stops: -2) { $0.rampIn = 60; $0.rampOut = 10 }] {
            let ramp = SpeedRamp(s, duration: 10)!
            var before = -1.0
            for i in 0...2000 {
                let clip = Double(i) / 200
                let played = ramp.playedTime(forClip: clip)
                XCTAssertGreaterThan(played, before, "time only goes forwards")
                before = played
                XCTAssertEqual(ramp.clipTime(forPlayed: played), clip, accuracy: 1e-9)
            }
            XCTAssertEqual(ramp.playedTime(forClip: 1.5), 1.5, "nothing changes before the stretch")
            XCTAssertEqual(ramp.playedTime(forClip: 10), ramp.playedDuration, accuracy: 1e-9)
            XCTAssertEqual(ramp.clipTime(forPlayed: ramp.playedDuration), 10, accuracy: 1e-9)
            // The clock runs at 1 / speed.
            for clip in [2.5, 3.7, 4.0, 5.2] {
                let h = 1e-4
                let rate = (ramp.playedTime(forClip: clip + h) - ramp.playedTime(forClip: clip - h)) / (2 * h)
                XCTAssertEqual(rate, 1 / ramp.speed(at: clip), accuracy: 0.01 / ramp.speed(at: clip))
            }
        }
    }

    func testSpeedIsSavedAndStaysWithTheFile() throws {
        var g = GradeSettings()
        g.speed = settings(.custom, stops: 1.5) { $0.rampIn = 10 }
        let back = try JSONDecoder().decode(GradeSettings.self, from: try JSONEncoder().encode(g))
        XCTAssertEqual(back, g)
        let old = try JSONDecoder().decode(GradeSettings.self, from: Data(#"{"version":1}"#.utf8))
        XCTAssertFalse(old.speed.isOn)
        XCTAssertEqual(GradeSettings().keepingInput(of: g).speed, g.speed)
    }

    // MARK: Sound

    private func tone(_ frequency: Double, seconds: Double, rate: Double = 8000) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    private func run(_ ramp: SpeedRamp, _ input: [Float], rate: Double = 8000, channels: Int = 1, piece: Int = 1000) -> [Float] {
        var r = SpeedResampler(ramp: ramp, sampleRate: rate, channels: channels)
        var out: [Float] = []
        var i = 0
        while i < input.count {
            let n = min(piece * channels, input.count - i)
            out += r.process(Array(input[i..<(i + n)]))
            i += n
        }
        return out + r.finish()
    }

    /// Times the signal goes from below zero to above.
    private func risings(_ x: ArraySlice<Float>) -> Int {
        zip(x, x.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
    }

    func testSoundOutsideTheStretchIsUntouched() {
        let ramp = SpeedRamp(held(stops: -1, start: 1, end: 2), duration: 4)!
        let input = tone(440, seconds: 4)
        let out = run(ramp, input)
        XCTAssertEqual(out.count, 8000 + 16000 + 16000)
        XCTAssertEqual(Array(out[0..<8000]), Array(input[0..<8000]))
        XCTAssertEqual(Array(out[24000...]), Array(input[16000...]))
        XCTAssertEqual(SpeedResampler(ramp: ramp, sampleRate: 8000, channels: 1).length(forSource: input.count), out.count)
    }

    func testSlowerIsLowerAndFasterIsHigher() {
        let input = tone(400, seconds: 4)
        let slow = run(SpeedRamp(held(stops: -1, start: 1, end: 3), duration: 4)!, input)
        XCTAssertEqual(slow.count, 8000 + 32000 + 8000)
        XCTAssertEqual(Double(risings(slow[8000..<40000])), 800, accuracy: 2, "as many waves, over twice the time")
        XCTAssertEqual(Double(slow[8000..<40000].map(abs).max()!), 1, accuracy: 0.01)
        let fast = run(SpeedRamp(held(stops: 1, start: 1, end: 3), duration: 4)!, input)
        XCTAssertEqual(fast.count, 8000 + 8000 + 8000)
        XCTAssertEqual(Double(risings(fast[8000..<16000])), 800, accuracy: 2)
        XCTAssertGreaterThan(fast[8000..<16000].map(abs).max()!, 0.9)
        // Through a ramp the pitch slides, and still every wave comes out.
        let sine = SpeedRamp(settings(.sine, stops: -2, start: 1, end: 3), duration: 4)!
        let slid = run(sine, input)
        XCTAssertEqual(slid.count, Int((sine.playedDuration * 8000).rounded()))
        XCTAssertEqual(Double(risings(slid[...])), 1600, accuracy: 3)
    }

    func testSoundDoesNotDependOnHowItArrives() {
        let ramp = SpeedRamp(settings(.saw, stops: 1.7, start: 0.5, end: 2.5), duration: 3)!
        var input: [Float] = []
        for (a, b) in zip(tone(300, seconds: 3), tone(470, seconds: 3)) {
            input += [a, b * 0.5]
        }
        let whole = run(ramp, input, channels: 2, piece: 100_000)
        XCTAssertEqual(run(ramp, input, channels: 2, piece: 1), whole)
        XCTAssertEqual(run(ramp, input, channels: 2, piece: 777), whole)
        XCTAssertEqual(whole.count % 2, 0)
        // Two channels stay two channels.
        let left = stride(from: 0, to: whole.count, by: 2).map { whole[$0] }
        let right = stride(from: 1, to: whole.count, by: 2).map { whole[$0] }
        XCTAssertEqual(left, run(ramp, tone(300, seconds: 3), piece: 500))
        XCTAssertEqual(Double(right.map(abs).max()!), 0.5, accuracy: 0.01)
    }

    func testSoundThatEndsEarly() {
        // The stretch runs to the end of the clip, and the sound stops a little short of it.
        let ramp = SpeedRamp(held(stops: -1, start: 1, end: 2), duration: 2)!
        let out = run(ramp, tone(200, seconds: 1.9))
        XCTAssertEqual(Double(out.count), 8000 + 0.9 * 16000, accuracy: 8)
        XCTAssertTrue(run(ramp, []).isEmpty)
        XCTAssertEqual(run(ramp, tone(200, seconds: 0.5)).count, 4000)
    }

    /// Reset leaves the stretch and the switch as they are.
    func testClearedKeepsTheStretch() {
        var s = SpeedSettings()
        s.enabled = true
        s.start = 1.5
        s.end = 4
        s.stops = 2
        s.shape = .saw
        s.easing = 10
        let cleared = s.cleared
        XCTAssertTrue(cleared.enabled)
        XCTAssertEqual(cleared.start, 1.5)
        XCTAssertEqual(cleared.end, 4)
        XCTAssertEqual(cleared.stops, SpeedSettings().stops)
        XCTAssertEqual(cleared.shape, SpeedSettings().shape)
        XCTAssertEqual(cleared.easing, SpeedSettings().easing)
        XCTAssertEqual(cleared.cleared, cleared)
    }

    /// As the exporter feeds it: a stereo tone in pieces of a frame's length. The result
    /// is as long as the ramp says and as loud as the tone was.
    func testToneInPiecesKeepsItsLengthAndLoudness() {
        let rate = 48000.0
        func tone(_ frames: Int) -> [Float] {
            var out = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let v = Float(sin(Double(i) / rate * 2 * .pi * 440) * 0.25)
                out[i * 2] = v
                out[i * 2 + 1] = v
            }
            return out
        }
        func run(_ settings: SpeedSettings, seconds: Double) -> (frames: Int, rms: Double, expected: Double) {
            let ramp = SpeedRamp(settings, duration: seconds)!
            var resampler = SpeedResampler(ramp: ramp, sampleRate: rate, channels: 2)
            let source = tone(Int(seconds * rate))
            var out: [Float] = []
            var at = 0
            while at < source.count {
                let end = min(at + 4000, source.count)
                out += resampler.process(Array(source[at..<end]))
                at = end
            }
            out += resampler.finish()
            let sum = out.reduce(0.0) { $0 + Double($1) * Double($1) }
            return (out.count / 2, (sum / Double(out.count)).squareRoot(), ramp.playedDuration)
        }
        var slow = SpeedSettings()
        slow.enabled = true
        slow.start = 0.25
        slow.end = 0.75
        slow.stops = -1
        slow.shape = .custom
        slow.rampIn = 0
        slow.rampOut = 0
        let a = run(slow, seconds: 1)
        XCTAssertEqual(a.frames, 72000)
        XCTAssertEqual(a.rms, 0.25 / 2.0.squareRoot(), accuracy: 0.004)

        var fast = slow
        fast.start = 0.5
        fast.end = 1
        fast.stops = 1
        let b = run(fast, seconds: 1.5)
        XCTAssertEqual(b.frames, 60000)
        XCTAssertEqual(b.rms, 0.25 / 2.0.squareRoot(), accuracy: 0.004)

        var sine = SpeedSettings()
        sine.enabled = true
        sine.start = 0.25
        sine.end = 1.25
        sine.stops = -2
        let c = run(sine, seconds: 1.5)
        XCTAssertEqual(Double(c.frames), c.expected * rate, accuracy: 2)
        XCTAssertGreaterThan(c.expected, 2)
        XCTAssertEqual(c.rms, 0.25 / 2.0.squareRoot(), accuracy: 0.004)
    }
}
