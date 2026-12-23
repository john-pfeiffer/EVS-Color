import AVFoundation
import CoreGraphics
import CoreVideo
import EVSColorCore
import EVSColorRender
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Development tool: writes synthetic sample media for trying the app without a camera.
//
//   evs-sample <output folder>
//
// It writes `sample-photo.png` (an ordinary sRGB picture) and `sample-flog.mov`
// (the same scene encoded as 10-bit Fujifilm F-Log in F-Gamut, with a sine tone as
// audio). The scene has a very bright sun, a colour chart and a grey ramp, so the
// conversion, highlight roll-off, glow and masks all have something to work on.
//
// It also writes `sample-wide.png`: a wall of straight lines as a GoPro in Wide would
// photograph it, to judge the lens correction by.

struct Scene {
    let width: Int
    let height: Int

    /// Scene-linear Rec.709 colour at a pixel; 0.18 is mid grey, the sun is far above 1.
    func color(x: Int, y: Int, sunX: Double) -> Vec3 {
        let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
        let aspect = Double(width) / Double(height)

        // Sky: deep blue overhead, pale and warm at the horizon.
        let horizon = 0.62
        var c: Vec3
        if v < horizon {
            let t = Float(v / horizon)
            let top = Vec3(0.08, 0.2, 0.55), low = Vec3(0.75, 0.62, 0.5)
            c = mix3(top, low, powf(t, 1.6))
        } else {
            // Ground: green falling off into shadow towards the viewer.
            let t = Float((v - horizon) / (1 - horizon))
            c = mix3(Vec3(0.16, 0.2, 0.07), Vec3(0.035, 0.05, 0.03), t)
        }

        // Hills along the horizon.
        let ridge = horizon - 0.07 - 0.05 * sin(u * 9.0) - 0.03 * sin(u * 23.0 + 1.3)
        if v > ridge && v < horizon + 0.02 {
            c = Vec3(0.05, 0.075, 0.06)
        }

        // The sun and its halo.
        let dx = (u - sunX) * aspect, dy = v - 0.2
        let d = (dx * dx + dy * dy).squareRoot()
        if d < 0.045 {
            c = Vec3(14, 12.5, 10)
        } else {
            let halo = Float(exp(-d * 9) * 1.4)
            c += Vec3(1.0, 0.8, 0.55) * halo
        }

        // Colour chart and grey ramp along the bottom.
        if v > 0.8 && v < 0.88 && u > 0.1 && u < 0.9 {
            let patches: [Vec3] = [
                Vec3(0.45, 0.06, 0.05), Vec3(0.5, 0.3, 0.04), Vec3(0.55, 0.5, 0.06), Vec3(0.08, 0.35, 0.09),
                Vec3(0.05, 0.3, 0.45), Vec3(0.05, 0.08, 0.4), Vec3(0.3, 0.07, 0.35), Vec3(0.4, 0.24, 0.18),
            ]
            let index = min(Int((u - 0.1) / 0.8 * Double(patches.count)), patches.count - 1)
            c = patches[index]
        }
        if v > 0.9 && v < 0.97 && u > 0.1 && u < 0.9 {
            let steps = 12.0
            let step = floor((u - 0.1) / 0.8 * steps)
            // From three stops under mid grey to two and a half over.
            c = Vec3(repeating: Float(0.18 * pow(2.0, -3.0 + step * 0.5)))
        }
        return c
    }
}

func srgbEncode(_ x: Float) -> Float {
    let v = min(max(x, 0), 1)
    return v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
}

func writePhoto(_ scene: Scene, to url: URL) throws {
    // A plain exposure for a display picture; the sun simply clips.
    try writePicture(width: scene.width, height: scene.height, to: url) { x, y in
        scene.color(x: x, y: y, sunX: 0.72) * 1.6
    }
}

/// A wall of evenly spaced straight lines, seen square on through GoPro's Wide lens: a
/// point at an angle θ from the axis lands at a radius of θ + 0.052 θ³, and the middle of
/// the frame's side edge is at 59°.
func writeWideChart(width: Int, height: Int, to url: URL) throws {
    let half = 59 * Double.pi / 180
    let edge = half + 0.052 * half * half * half
    func wall(_ px: Double, _ py: Double) -> Vec3 {
        // Position in half-widths from the centre, then the angle that lands there.
        let x = px / Double(width) * 2 - 1
        let y = (py - Double(height) / 2) / Double(width) * 2
        let r = (x * x + y * y).squareRoot()
        var angle = r * edge
        for _ in 0..<8 {
            angle -= (angle + 0.052 * angle * angle * angle - r * edge) / (1 + 0.156 * angle * angle)
        }
        let scale = r > 0 ? tan(angle) / r : edge
        let wx = x * scale, wy = y * scale
        // Lines a quarter of the distance to the wall apart, every fourth one heavier.
        func line(_ v: Double) -> Bool {
            let nearest = (v / 0.25).rounded()
            return abs(v - nearest * 0.25) < (nearest.truncatingRemainder(dividingBy: 4) == 0 ? 0.014 : 0.006)
        }
        if line(wx) || line(wy) { return Vec3(0.02, 0.025, 0.03) }
        let checker = (Int((wx / 0.25).rounded(.down)) + Int((wy / 0.25).rounded(.down))) % 2 == 0
        return checker ? Vec3(0.62, 0.6, 0.56) : Vec3(0.42, 0.47, 0.52)
    }
    try writePicture(width: width, height: height, to: url) { x, y in
        // Four samples a pixel, so the lines have smooth edges.
        var sum = Vec3(repeating: 0)
        for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
            sum += wall(Double(x) + dx, Double(y) + dy)
        }
        return sum * 0.25
    }
}

/// Writes a PNG from linear colours.
func writePicture(width: Int, height: Int, to url: URL, color: (Int, Int) -> Vec3) throws {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let c = color(x, y)
            let i = (y * width + x) * 4
            bytes[i] = UInt8(srgbEncode(c.x) * 255 + 0.5)
            bytes[i + 1] = UInt8(srgbEncode(c.y) * 255 + 0.5)
            bytes[i + 2] = UInt8(srgbEncode(c.z) * 255 + 0.5)
        }
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let image = CGImage(
              width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
              bytesPerRow: width * 4, space: space,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw VideoExportError.cannotWrite("sample photo")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw VideoExportError.cannotWrite("sample photo") }
}

/// Fills a 10-bit 4:2:0 buffer with the scene as F-Log in F-Gamut.
func fillFLog(_ buffer: CVPixelBuffer, scene: Scene, sunX: Double) {
    let toGamut = ColorMath.convert(from: .rec709, to: .rec2020)
    let rows = YCbCr.fromRGBRows(matrix: .bt709, bitDepth: 10, containerBits: 16, fullRange: false)
    let w = scene.width, h = scene.height
    var encoded = [Vec3](repeating: Vec3(repeating: 0), count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            let linear = toGamut.apply(scene.color(x: x, y: y, sunX: sunX))
            encoded[y * w + x] = LogCurves.encode(max3(linear, 0), .fLog)
        }
    }
    func code(_ row: Vec4, _ c: Vec3) -> UInt16 {
        let v = dot3(row.xyz, c) + row.w
        return UInt16(min(max(v, 0), 1) * 65535 + 0.5) & 0xFFC0
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<h {
            let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<w {
                row[x] = code(rows[0], encoded[y * w + x])
            }
        }
    }
    if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for y in 0..<(h / 2) {
            let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<(w / 2) {
                // Average the 2×2 block each chroma sample stands for.
                let a = encoded[(y * 2) * w + x * 2], b = encoded[(y * 2) * w + x * 2 + 1]
                let c = encoded[(y * 2 + 1) * w + x * 2], d = encoded[(y * 2 + 1) * w + x * 2 + 1]
                let mean = (a + b + c + d) * 0.25
                row[x * 2] = code(rows[1], mean)
                row[x * 2 + 1] = code(rows[2], mean)
            }
        }
    }
    PixelBufferTextureCache.tagRec709(buffer)
}

/// One buffer of a 440 Hz stereo tone as 16-bit PCM.
func toneBuffer(startSample: Int, count: Int, sampleRate: Double) throws -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(
        mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
        mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
        magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr,
        let format else {
        throw VideoExportError.cannotWrite("sample audio format")
    }
    var samples = [Int16](repeating: 0, count: count * 2)
    for i in 0..<count {
        let t = Double(startSample + i) / sampleRate
        let value = Int16(sin(t * 2 * .pi * 440) * 6000)
        samples[i * 2] = value
        samples[i * 2 + 1] = value
    }
    let byteCount = samples.count * 2
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
        dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
        let block else {
        throw VideoExportError.cannotWrite("sample audio block")
    }
    let status = samples.withUnsafeBytes { raw in
        CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
    }
    guard status == noErr else { throw VideoExportError.cannotWrite("sample audio copy") }
    var sample: CMSampleBuffer?
    guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: count,
        presentationTimeStamp: CMTime(value: CMTimeValue(startSample), timescale: CMTimeScale(sampleRate)),
        packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
        let sample else {
        throw VideoExportError.cannotWrite("sample audio buffer")
    }
    return sample
}

func writeMovie(_ scene: Scene, frames: Int, fps: Int32, to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.proRes422,
        AVVideoWidthKey: scene.width,
        AVVideoHeightKey: scene.height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: scene.width,
        kCVPixelBufferHeightKey as String: scene.height,
    ])
    // Uncompressed PCM audio, as the X-T4 records it.
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48000,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ])
    audio.expectsMediaDataInRealTime = false
    writer.add(video)
    writer.add(audio)
    guard writer.startWriting() else { throw writer.error ?? VideoExportError.cannotWrite("sample movie") }
    writer.startSession(atSourceTime: .zero)

    // Each track is fed whenever it asks for more. The writer interleaves the two, so it
    // stops accepting one track until the other has caught up; feeding them in a fixed
    // order can therefore wait for ever.
    let sampleRate = 48000.0
    let samplesPerFrame = Int(sampleRate) / Int(fps)
    var frame = 0, chunk = 0, idle = 0
    while frame < frames || chunk < frames {
        var progressed = false
        if frame < frames && video.isReadyForMoreMediaData {
            guard let buffer = PixelBufferTextureCache.makePixelBuffer(
                width: scene.width, height: scene.height, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) else {
                throw VideoExportError.cannotWrite("sample frame buffer")
            }
            // The sun drifts across the sky so playback is visibly moving.
            let sunX = 0.6 + 0.2 * Double(frame) / Double(max(frames - 1, 1))
            fillFLog(buffer, scene: scene, sunX: sunX)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw writer.error ?? VideoExportError.cannotWrite("sample frame")
            }
            frame += 1
            if frame == frames { video.markAsFinished() }
            progressed = true
        }
        if chunk < frames && audio.isReadyForMoreMediaData {
            let tone = try toneBuffer(startSample: chunk * samplesPerFrame, count: samplesPerFrame, sampleRate: sampleRate)
            guard audio.append(tone) else {
                throw writer.error ?? VideoExportError.cannotWrite("sample audio")
            }
            chunk += 1
            if chunk == frames { audio.markAsFinished() }
            progressed = true
        }
        if progressed {
            idle = 0
        } else {
            idle += 1
            if idle > 15000 { throw writer.error ?? VideoExportError.cannotWrite("the sample movie writer stalled") }
            usleep(1000)
        }
    }
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? VideoExportError.cannotWrite("sample movie") }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: evs-sample <output folder>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let photo = folder.appendingPathComponent("sample-photo.png")
    let movie = folder.appendingPathComponent("sample-flog.mov")
    let chart = folder.appendingPathComponent("sample-wide.png")
    try writePhoto(Scene(width: 1500, height: 1000), to: photo)
    try writeWideChart(width: 1600, height: 900, to: chart)
    try writeMovie(Scene(width: 1280, height: 720), frames: 72, fps: 24, to: movie)
    print(photo.path)
    print(movie.path)
    print(chart.path)
} catch {
    FileHandle.standardError.write(Data("evs-sample: \(error.localizedDescription)\n".utf8))
    exit(1)
}
