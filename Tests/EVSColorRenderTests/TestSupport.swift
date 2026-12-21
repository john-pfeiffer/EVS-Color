import AVFoundation
import CoreVideo
import EVSColorCore
import Metal
import XCTest
@testable import EVSColorRender

func makeRenderer() throws -> Renderer {
    do {
        return try Renderer()
    } catch RendererError.noDevice {
        throw XCTSkip("no Metal device on this machine")
    }
}

/// Deterministic pseudo-random numbers so failures are reproducible.
struct LCG {
    var state: UInt32
    mutating func next() -> Float {
        state = state &* 1664525 &+ 1013904223
        return Float(state >> 8) / Float(1 << 24)
    }
}

/// RGBA float pixels with random colours plus the extremes.
func randomPixels(width: Int, height: Int, seed: UInt32 = 7) -> [Float] {
    var rng = LCG(state: seed)
    var px = [Float](repeating: 1, count: width * height * 4)
    for i in 0..<(width * height) {
        px[i * 4] = rng.next()
        px[i * 4 + 1] = rng.next()
        px[i * 4 + 2] = rng.next()
    }
    let fixed: [Vec3] = [Vec3(0, 0, 0), Vec3(1, 1, 1), Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1), Vec3(0.5, 0.5, 0.5), Vec3(0.18, 0.18, 0.18)]
    for (i, c) in fixed.enumerated() where i < width * height {
        px[i * 4] = c.x
        px[i * 4 + 1] = c.y
        px[i * 4 + 2] = c.z
    }
    return px
}

func solidPixels(width: Int, height: Int, _ color: Vec3) -> [Float] {
    var px = [Float](repeating: 1, count: width * height * 4)
    for i in 0..<(width * height) {
        px[i * 4] = color.x
        px[i * 4 + 1] = color.y
        px[i * 4 + 2] = color.z
    }
    return px
}

func pixel(_ rgba: [Float], _ width: Int, _ x: Int, _ y: Int) -> Vec3 {
    let i = (y * width + x) * 4
    return Vec3(rgba[i], rgba[i + 1], rgba[i + 2])
}

/// The four colour bars used by the video tests, as 10-bit BT.709 video-range codes.
let testBars: [(y: Int, cb: Int, cr: Int)] = [
    (940, 512, 512), // white
    (64, 512, 512),  // black
    (250, 409, 960), // red
    (502, 512, 512), // mid grey
]

/// Expected R′G′B′ for a bar, through the same matrix the renderer uses.
func expectedRGB(forBar bar: (y: Int, cb: Int, cr: Int)) -> Vec3 {
    let rows = YCbCr.toRGBRows(matrix: .bt709, bitDepth: 10, containerBits: 16, fullRange: false)
    let s = Vec3(Float(bar.y << 6) / 65535, Float(bar.cb << 6) / 65535, Float(bar.cr << 6) / 65535)
    return Vec3(dot3(rows[0].xyz, s) + rows[0].w, dot3(rows[1].xyz, s) + rows[1].w, dot3(rows[2].xyz, s) + rows[2].w)
}

/// Fills a 10-bit biplanar buffer with vertical colour bars, optionally dimmed over time.
func fillBars(_ buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    let barWidth = max(w / testBars.count, 1)
    if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<h {
            let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<w {
                let bar = testBars[min(x / barWidth, testBars.count - 1)]
                row[x] = UInt16(bar.y << 6)
            }
        }
    }
    if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let cw = CVPixelBufferGetWidthOfPlane(buffer, 1), ch = CVPixelBufferGetHeightOfPlane(buffer, 1)
        for y in 0..<ch {
            let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<cw {
                let bar = testBars[min((x * 2) / barWidth, testBars.count - 1)]
                row[x * 2] = UInt16(bar.cb << 6)
                row[x * 2 + 1] = UInt16(bar.cr << 6)
            }
        }
    }
    PixelBufferTextureCache.tagRec709(buffer)
}

/// Writes a short 10-bit ProRes clip of colour bars and returns its URL.
func makeTestMovie(width: Int = 320, height: Int = 180, frames: Int = 12, transform: CGAffineTransform = .identity,
                   name: String = "evs-test-source") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.proRes422,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    input.transform = transform
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? VideoExportError.cannotWrite("test movie") }
    writer.startSession(atSourceTime: .zero)
    for i in 0..<frames {
        var waited = 0
        while !input.isReadyForMoreMediaData && waited < 5000 {
            usleep(2000)
            waited += 1
        }
        guard let buffer = PixelBufferTextureCache.makePixelBuffer(
            width: width, height: height, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) else {
            throw VideoExportError.cannotWrite("test buffer")
        }
        fillBars(buffer)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 24)) else {
            throw writer.error ?? VideoExportError.cannotWrite("test frame")
        }
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? VideoExportError.cannotWrite("test movie") }
    return url
}

struct DecodedMovie {
    var width: Int
    var height: Int
    var frameCount: Int
    /// R′G′B′ of the first frame, RGBA floats, top row first.
    var firstFrame: [Float]
}

/// Decodes a movie with AVFoundation and converts its first frame to R′G′B′ on the CPU,
/// independently of the renderer.
func decodeMovie(_ url: URL) async throws -> DecodedMovie {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw VideoExportError.noVideoTrack
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
    ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? VideoExportError.cannotRead("test decode") }
    var count = 0
    var first: [Float] = []
    var width = 0, height = 0
    while let sample = output.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        if count == 0 {
            width = CVPixelBufferGetWidth(buffer)
            height = CVPixelBufferGetHeight(buffer)
            let rows = YCbCr.toRGBRows(matrix: PixelBufferTextureCache.matrix(of: buffer), bitDepth: 10, containerBits: 16, fullRange: false)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            first = [Float](repeating: 1, count: width * height * 4)
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                for y in 0..<height {
                    let yRow = (yBase + y * yStride).assumingMemoryBound(to: UInt16.self)
                    let cRow = (cBase + (y / 2) * cStride).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        let s = Vec3(Float(yRow[x]) / 65535, Float(cRow[(x / 2) * 2]) / 65535, Float(cRow[(x / 2) * 2 + 1]) / 65535)
                        let i = (y * width + x) * 4
                        first[i] = dot3(rows[0].xyz, s) + rows[0].w
                        first[i + 1] = dot3(rows[1].xyz, s) + rows[1].w
                        first[i + 2] = dot3(rows[2].xyz, s) + rows[2].w
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        count += 1
    }
    return DecodedMovie(width: width, height: height, frameCount: count, firstFrame: first)
}

func assertColor(_ a: Vec3, _ b: Vec3, accuracy: Float, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let d = abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z)
    if max(abs(a.x - b.x), max(abs(a.y - b.y), abs(a.z - b.z))) > accuracy {
        XCTFail("\(message): got \(a), expected \(b) (sum diff \(d))", file: file, line: line)
    }
}
