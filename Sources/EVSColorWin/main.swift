import CEVSWin
import EVSColorCore
import EVSColorD3D
import EVSMedia
import Foundation

// EVS Color for Windows.
//
//   EVSColorWin [files…]               opens the files
//   EVSColorWin --samples DIR          writes pictures and a clip to try the app with into DIR, and ends
//   EVSColorWin --describe MOVIE FILE  writes what a movie holds into FILE, and ends
//   EVSColorWin --play MOVIE FILE      plays a movie without a window, steps and jumps in
//                                      it, and writes into FILE what came of it
//
// For the check that works the app from outside, the environment may name: EVS_LIBRARY,
// a folder to keep grades, presets and LUTs in instead of the usual one; EVS_UI_MAP, a
// file to describe the window in after every frame; EVS_LOG, a file to write what
// happens to. With either of the last two, problems go to the log and not to a dialog.

/// Writes a raw file and a photo of the same made-up scene.
func writeSamples(to folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let scene = SampleScene(width: 1500, height: 1000)
    let raw = folder.appendingPathComponent("sample-d300.nef")
    try scene.nikonRaw(pictureControl: .vivid).write(to: raw)
    if Media.isAvailable {
        let clip = folder.appendingPathComponent("sample-clip.mov")
        try writeSampleClip(to: clip)
        print(clip.path)
    }

    // A plain exposure for a display picture; the sun simply clips.
    var pixels = [UInt16](repeating: 65535, count: scene.width * scene.height * 4)
    for y in 0..<scene.height {
        for x in 0..<scene.width {
            let c = scene.color(x: x, y: y, sunX: 0.72) * 1.6
            let i = (y * scene.width + x) * 4
            for (offset, value) in [c.x, c.y, c.z].enumerated() {
                let linear = Double(min(max(value, 0), 1))
                let encoded = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
                pixels[i + offset] = UInt16((encoded * 65535).rounded())
            }
        }
    }
    let photo = folder.appendingPathComponent("sample-photo.png")
    var message = [CChar](repeating: 0, count: 512)
    guard evs_image_save(wide(photo.path), EVSFilePNG, Int32(scene.width), Int32(scene.height), pixels, 1, &message, Int32(message.count)) != 0 else {
        throw RendererError.resource("the sample photo: " + message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }
    print(raw.path)
    print(photo.path)
}

/// Writes four seconds of the made-up scene with the sun moving across it, and a tone.
func writeSampleClip(to url: URL) throws {
    let width = 640, height = 360, rate = 24, seconds = 4
    let scene = SampleScene(width: width, height: height)
    let writer = try MovieWriter(url: url, codec: .proRes422HQ, width: width, height: height, rateNumerator: rate, rateDenominator: 1,
                                 bitRate: 0, audio: (48000, 2))
    var pixels = [UInt16](repeating: 65535, count: width * height * 4)
    var sound = [Float](repeating: 0, count: 48000 / rate * 2)
    var phase = 0.0
    for frame in 0..<(rate * seconds) {
        let sunX = 0.15 + 0.7 * Double(frame) / Double(rate * seconds - 1)
        for y in 0..<height {
            for x in 0..<width {
                let c = scene.color(x: x, y: y, sunX: sunX) * 1.6
                let i = (y * width + x) * 4
                for (offset, value) in [c.x, c.y, c.z].enumerated() {
                    let linear = Double(min(max(value, 0), 1))
                    // The curve of video, for a clip that opens with the Standard profile.
                    let encoded = linear < 0.018 ? linear * 4.5 : 1.099 * pow(linear, 0.45) - 0.099
                    pixels[i + offset] = UInt16((encoded * 65535).rounded())
                }
            }
        }
        try pixels.withUnsafeBufferPointer { try writer.write(pixels: $0.baseAddress!, stride: width * 8) }
        for n in 0..<(sound.count / 2) {
            let value = Float(sin(phase) * 0.2)
            sound[n * 2] = value
            sound[n * 2 + 1] = value
            phase += 2 * Double.pi * 440 / 48000
        }
        try writer.write(audio: sound)
    }
    try writer.finish()
}

/// What a movie holds, counted by reading all of it.
func describe(_ url: URL) throws -> String {
    let movie = try Movie(url: url)
    let info = movie.info
    var frames = 0
    var last = 0.0
    while let end = try movie.withNextFrame({ $0.time + $0.duration }) {
        frames += 1
        last = end
    }
    var soundFrames = 0
    if info.hasAudio {
        movie.seekAudio(to: 0)
        while let more = movie.readAudio(frames: 4096, rate: 48000, channels: 2) {
            soundFrames += more.samples.count / 2
        }
    }
    return "size \(info.displayWidth)x\(info.displayHeight)\nframes \(frames)\nseconds \(String(format: "%.3f", last))\n"
        + "codec \(info.codec)\nbits \(info.bitDepth)\nsound \(String(format: "%.3f", Double(soundFrames) / 48000))\n"
}

/// Plays a movie without a window, the way the window would: plays, pauses, steps,
/// jumps, reads earlier frames and changes speed, and says what frames came of it.
func playCheck(_ url: URL, into report: URL) throws -> String {
    let woken = DispatchSemaphore(value: 0)
    let player = try Player(url: url) { woken.signal() }
    // Each line is written as it comes, so that a check that stops halfway says where.
    var lines: [String] = [] {
        didSet {
            try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: report)
        }
    }
    var shown: [Double] = [], earlier: [Double] = []
    /// Takes frames as they come, until `done` says so or the time is up.
    func pump(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() {
            _ = woken.wait(timeout: .now() + 0.01)
            let got = player.advance()
            for frame in got.frames {
                if frame.isShown {
                    shown.append(frame.frame.time)
                } else {
                    earlier.append(frame.frame.time)
                }
            }
            if let problem = got.problem {
                lines.append("problem \(problem)")
            }
        }
    }
    func settle() {
        pump(5) { !player.isJumping && !shown.isEmpty }
        pump(0.05)
    }
    func text(_ value: Double) -> String { String(format: "%.4f", value) }
    let frame = player.info.frameDuration

    settle()
    lines.append("first \(text(shown.last ?? -1)) of \(text(player.duration)) at \(text(player.info.frameRate)) a second")

    shown = []
    let clock = Date()
    player.play()
    pump(1.0)
    player.pause()
    let ran = Date().timeIntervalSince(clock)
    pump(0.05)
    let inOrder = zip(shown, shown.dropFirst()).allSatisfy { $0 < $1 }
    lines.append("played \(shown.count) frames in \(text(ran)) s to \(text(player.time)), in order \(inOrder)")

    shown = []
    player.seek(to: player.duration / 2)
    settle()
    let middle = shown.last ?? -1
    lines.append("jump to \(text(player.duration / 2)) shows \(text(middle))")

    shown = []
    player.step(1)
    settle()
    lines.append("step on shows \(text(shown.last ?? -1)), \(text(((shown.last ?? -1) - middle) / frame)) frames on")
    shown = []
    player.step(-1)
    settle()
    lines.append("step back shows \(text(shown.last ?? -1))")

    shown = []
    earlier = []
    player.readEarlierFrames(over: 0.3)
    settle()
    lines.append("earlier frames \(earlier.count) from \(text(earlier.first ?? -1)) before \(text(shown.last ?? -1))")

    shown = []
    player.seek(to: player.duration)
    settle()
    lines.append("jump to the end shows \(text(shown.last ?? -1))")
    shown = []
    player.play()
    pump(0.5)
    let restarted = player.isPlaying
    player.pause()
    pump(0.05)
    lines.append("play at the end starts over \(restarted), now at \(text(player.time))")

    // Half speed over the middle half of the clip: a second of playing covers less.
    var speed = SpeedSettings()
    speed.enabled = true
    speed.start = player.duration * 0.25
    speed.end = player.duration * 0.75
    speed.stops = -1
    speed.shape = .custom
    speed.rampIn = 0
    speed.rampOut = 0
    player.speedRamp = SpeedRamp(speed, duration: player.duration)
    shown = []
    player.seek(to: speed.start)
    settle()
    let from = player.time
    let slowClock = Date()
    player.play()
    pump(1.0)
    player.pause()
    let slowRan = Date().timeIntervalSince(slowClock)
    pump(0.05)
    lines.append("at half speed \(text(slowRan)) s of playing covered \(text(player.time - from)) s of the clip")

    player.speedRamp = nil
    shown = []
    player.seek(to: max(player.duration - 0.5, 0))
    settle()
    player.play()
    pump(3) { !player.isPlaying }
    lines.append("played to the end \(!player.isPlaying), at \(text(player.time)), last frame \(text(shown.last ?? -1))")
    player.close()
    lines.append("closed")
    return lines.joined(separator: "\n") + "\n"
}

/// Does one of the jobs that need no window, and ends the program. What went wrong
/// goes where the result would have gone, for whoever waits for it.
func finish(_ report: URL?, _ work: () throws -> String) -> Never {
    do {
        let text = try work()
        if let report {
            try Data(text.utf8).write(to: report)
        }
        print(text)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("EVS Color: \(error)\n".utf8))
        if let report {
            try? Data("problem \(error)\n".utf8).write(to: report)
        }
        exit(1)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment

do {
    if let flag = arguments.firstIndex(of: "--samples") {
        guard flag + 1 < arguments.count else {
            throw RendererError.resource("a folder after --samples")
        }
        let folder = URL(fileURLWithPath: arguments[flag + 1])
        finish(nil) {
            try writeSamples(to: folder)
            return ""
        }
    }
    if let flag = arguments.firstIndex(of: "--play") {
        guard flag + 2 < arguments.count else {
            throw RendererError.resource("a movie and a file after --play")
        }
        let report = URL(fileURLWithPath: arguments[flag + 2])
        finish(report) { try playCheck(URL(fileURLWithPath: arguments[flag + 1]), into: report) }
    }
    if let flag = arguments.firstIndex(of: "--describe") {
        guard flag + 2 < arguments.count else {
            throw RendererError.resource("a movie and a file after --describe")
        }
        finish(URL(fileURLWithPath: arguments[flag + 2])) { try describe(URL(fileURLWithPath: arguments[flag + 1])) }
    }
    let device = try GPUDevice()
    let library = environment["EVS_LIBRARY"].map { Library(root: URL(fileURLWithPath: $0)) } ?? Library()
    let app = try App(device: device, library: library)
    app.mapPath = environment["EVS_UI_MAP"]
    app.logPath = environment["EVS_LOG"]
    app.quiet = app.mapPath != nil || app.logPath != nil
    app.run(opening: arguments.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) })
} catch {
    let text = "EVS Color could not start: \(error)"
    FileHandle.standardError.write(Data((text + "\n").utf8))
    if let path = environment["EVS_LOG"] {
        try? Data((text + "\n").utf8).write(to: URL(fileURLWithPath: path))
    } else {
        _ = evs_dialog_message(nil, wide("EVS Color"), wide(text), 1, 0)
    }
    exit(1)
}
