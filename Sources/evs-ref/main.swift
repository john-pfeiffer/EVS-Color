import EVSColorCore
import Foundation

// evs-ref: runs the CPU reference grade over a PPM image or a Nikon D300 raw file.
//
// A development tool for looking at what the colour pipeline does without a GPU:
//   evs-ref in.ppm out.ppm [--settings grade.json] [--simulate fLog|fLog2|gpLog|goProFlat]
//           [--look look.cube] [--tech tech.cube] [--exposure-offset stops]
//   evs-ref in.nef out.ppm [--picture-control standard|neutral|vivid|...] [--settings ...]
//   evs-ref --cubes folder     writes the Picture Controls as .cube looks
//   evs-ref --sample-raw file.nef [--picture-control vivid]
//                              writes a made-up scene as a Nikon D300 raw file
//
// A raw file is developed by the app's own decoder and opens with the Picture Control
// the camera was set to, as it does in the app.
//
// --simulate treats the input as an ordinary sRGB picture and first re-encodes it the
// way that camera profile would have recorded it, so log conversions can be judged
// against a known-good original.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

struct Image {
    var width: Int
    var height: Int
    var pixels: [Vec3]
}

func readPPM(_ path: String) -> Image {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    let bytes = [UInt8](data)
    var pos = 0
    func token() -> String {
        while pos < bytes.count {
            if bytes[pos] == 0x23 {
                while pos < bytes.count && bytes[pos] != 0x0A { pos += 1 }
            } else if bytes[pos] == 0x20 || bytes[pos] == 0x0A || bytes[pos] == 0x0D || bytes[pos] == 0x09 {
                pos += 1
            } else {
                break
            }
        }
        let start = pos
        while pos < bytes.count && !(bytes[pos] == 0x20 || bytes[pos] == 0x0A || bytes[pos] == 0x0D || bytes[pos] == 0x09) { pos += 1 }
        return String(decoding: bytes[start..<pos], as: UTF8.self)
    }
    guard token() == "P6" else { fail("\(path) is not a binary PPM (P6)") }
    guard let w = Int(token()), let h = Int(token()), let maxVal = Int(token()) else { fail("bad PPM header") }
    pos += 1
    var pixels = [Vec3](repeating: Vec3(repeating: 0), count: w * h)
    let scale = 1 / Float(maxVal)
    if maxVal > 255 {
        for i in 0..<(w * h) {
            let o = pos + i * 6
            pixels[i] = Vec3(
                Float(Int(bytes[o]) << 8 | Int(bytes[o + 1])),
                Float(Int(bytes[o + 2]) << 8 | Int(bytes[o + 3])),
                Float(Int(bytes[o + 4]) << 8 | Int(bytes[o + 5]))) * scale
        }
    } else {
        for i in 0..<(w * h) {
            let o = pos + i * 3
            pixels[i] = Vec3(Float(bytes[o]), Float(bytes[o + 1]), Float(bytes[o + 2])) * scale
        }
    }
    return Image(width: w, height: h, pixels: pixels)
}

func writePPM(_ image: Image, _ path: String) {
    var out = Data("P6\n\(image.width) \(image.height)\n255\n".utf8)
    var body = [UInt8](repeating: 0, count: image.width * image.height * 3)
    for (i, p) in image.pixels.enumerated() {
        let c = saturate3(p) * 255 + Vec3(repeating: 0.5)
        body[i * 3] = UInt8(c.x)
        body[i * 3 + 1] = UInt8(c.y)
        body[i * 3 + 2] = UInt8(c.z)
    }
    out.append(contentsOf: body)
    _ = FileManager.default.createFile(atPath: path, contents: out)
}

var args = Array(CommandLine.arguments.dropFirst())
var positional: [String] = []
var settingsPath: String?
var simulate: InputProfile?
var lookPath: String?
var techPath: String?
var exposureOffset: Float = 0
var dumpSimulated: String?
var pictureControl: PictureControl?
var cubesFolder: String?
var sampleRaw: String?

while !args.isEmpty {
    let a = args.removeFirst()
    func value() -> String {
        guard !args.isEmpty else { fail("\(a) needs a value") }
        return args.removeFirst()
    }
    switch a {
    case "--settings": settingsPath = value()
    case "--simulate":
        switch value() {
        case "fLog": simulate = .fLog
        case "fLog2": simulate = .fLog2
        case "gpLog": simulate = .gpLog
        case "goProFlat": simulate = .goProFlat
        case let other: fail("unknown profile \(other)")
        }
    case "--look": lookPath = value()
    case "--tech": techPath = value()
    case "--exposure-offset": exposureOffset = Float(value()) ?? 0
    case "--dump-simulated": dumpSimulated = value()
    case "--picture-control":
        let name = value()
        guard let control = PictureControl(rawValue: name) else {
            fail("unknown Picture Control \(name); one of \(PictureControl.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        pictureControl = control
    case "--cubes": cubesFolder = value()
    case "--sample-raw": sampleRaw = value()
    default: positional.append(a)
    }
}
if let folder = cubesFolder {
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for control in PictureControl.libraryLooks {
        let path = folder + "/" + control.lutName + ".cube"
        guard FileManager.default.createFile(atPath: path, contents: Data(control.cube().cubeFileText().utf8)) else { fail("cannot write \(path)") }
    }
    exit(0)
}
if let path = sampleRaw {
    let file = SampleScene(width: 1500, height: 1000).nikonRaw(pictureControl: pictureControl ?? .standard)
    guard FileManager.default.createFile(atPath: path, contents: file) else { fail("cannot write \(path)") }
    exit(0)
}
guard positional.count == 2 else {
    fail("usage: evs-ref in.ppm|in.nef out.ppm [--settings grade.json] [--simulate profile] [--look f.cube] [--tech f.cube] [--picture-control name]")
}

var settings = GradeSettings()
if let path = settingsPath {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do {
        settings = try JSONDecoder().decode(GradeSettings.self, from: data)
    } catch {
        fail("bad settings: \(error)")
    }
}

func loadLUT(_ path: String?) -> CubeLUT? {
    guard let path = path else { return nil }
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do {
        return try CubeLUT.parse(data)
    } catch {
        fail("\(path): \(error.localizedDescription)")
    }
}
let look = loadLUT(lookPath)
var tech = loadLUT(techPath)
if look != nil && settings.look.lut == nil { settings.look.lut = "cli" }
if tech != nil {
    settings.input.conversion = .lut
    settings.input.conversionLUT = "cli"
}

/// A Nikon raw file, developed, as the picture the grade starts from.
func readRaw(_ path: String) -> Image {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do {
        let file = try NikonFile(data)
        let picture = try file.develop()
        if settingsPath == nil {
            settings.input.profile = .nikonRaw
            settings.input.pictureControl = file.settings.pictureControl ?? .standard
        }
        if let control = pictureControl {
            settings.input.profile = .nikonRaw
            settings.input.pictureControl = control
        }
        var pixels = [Vec3](repeating: Vec3(repeating: 0), count: picture.width * picture.height)
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                pixels[y * picture.width + x] = picture.pixel(x, y)
            }
        }
        return Image(width: picture.width, height: picture.height, pixels: pixels)
    } catch {
        fail("\(path): \(error.localizedDescription)")
    }
}

var image = NikonFile.hasRawExtension(positional[0]) ? readRaw(positional[0]) : readPPM(positional[0])
if let conversion = settings.input.rawConversion(chosen: tech) {
    tech = conversion
}

if let profile = simulate {
    // sRGB picture → the code values this camera profile would have recorded.
    settings.input.profile = profile
    let gamut = GradeUniforms.resolvedPrimaries(settings.input, context: GradeContext())
    let toCamera = ColorMath.convert(from: .rec709, to: gamut)
    let gain = powf(2, exposureOffset) / Float(profile.sceneScale)
    for i in 0..<image.pixels.count {
        // Undo a typical camera rendering: display gamma, then mid grey back to 18%.
        var lin = pow3(image.pixels[i], 2.4) * (0.18 / 0.14)
        lin = toCamera.apply(lin) * gain
        image.pixels[i] = saturate3(LogCurves.encode(max3(lin, 0), profile))
    }
    if let path = dumpSimulated { writePPM(image, path) }
}

// Straighten the lens first, as the shader does: it grades what it samples.
if let map = LensMap(settings.lens, aspect: Double(image.width) / Double(image.height)) {
    let recorded = image
    func pixel(_ x: Int, _ y: Int) -> Vec3 {
        recorded.pixels[min(max(y, 0), recorded.height - 1) * recorded.width + min(max(x, 0), recorded.width - 1)]
    }
    for y in 0..<image.height {
        for x in 0..<image.width {
            let uv = map.source(at: Vec2((Float(x) + 0.5) / Float(image.width), (Float(y) + 0.5) / Float(image.height)))
            let sx = uv.x * Float(image.width) - 0.5, sy = uv.y * Float(image.height) - 0.5
            let ix = Int(sx.rounded(.down)), iy = Int(sy.rounded(.down))
            let above = mix3(pixel(ix, iy), pixel(ix + 1, iy), sx - Float(ix))
            let below = mix3(pixel(ix, iy + 1), pixel(ix + 1, iy + 1), sx - Float(ix))
            image.pixels[y * image.width + x] = mix3(above, below, sy - Float(iy))
        }
    }
}

let pipeline = ReferencePipeline(
    settings: settings, aspect: Float(image.width) / Float(image.height), techLUT: tech, lookLUT: look)
var out = image
for y in 0..<image.height {
    for x in 0..<image.width {
        let uv = Vec2((Float(x) + 0.5) / Float(image.width), (Float(y) + 0.5) / Float(image.height))
        out.pixels[y * image.width + x] = pipeline.grade(image.pixels[y * image.width + x], uv: uv)
    }
}
writePPM(out, positional[1])
