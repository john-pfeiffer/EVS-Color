import EVSColorCore
import XCTest
@testable import EVSColorD3D

// The helpers of the Mac's renderer tests, for the Direct3D renderer.

enum Shared {
    /// One device for all tests, so each shader is compiled once. Windows' software
    /// renderer: the same arithmetic on every machine, with or without a graphics card.
    static let device = Result { try GPUDevice(software: true) }
}

func makeRenderer() throws -> Renderer {
    do {
        return try Renderer(device: Shared.device.get())
    } catch RendererError.noDevice {
        throw XCTSkip("no Direct3D on this machine")
    }
}

/// A folder of its own for the files of one test.
func scratchFolder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("evs-d3d-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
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

func assertColor(_ a: Vec3, _ b: Vec3, accuracy: Float, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let d = abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z)
    if max(abs(a.x - b.x), max(abs(a.y - b.y), abs(a.z - b.z))) > accuracy {
        XCTFail("\(message): got \(a), expected \(b) (sum diff \(d))", file: file, line: line)
    }
}
