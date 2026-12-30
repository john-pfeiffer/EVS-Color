import CEVSWin
import EVSColorCore
import EVSColorD3D
import Foundation

// EVS Color for Windows.
//
//   EVSColorWin [files…]       opens the files
//   EVSColorWin --samples DIR  writes pictures to try the app with into DIR, and ends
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

let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment

do {
    if let flag = arguments.firstIndex(of: "--samples") {
        guard flag + 1 < arguments.count else {
            throw RendererError.resource("a folder after --samples")
        }
        try writeSamples(to: URL(fileURLWithPath: arguments[flag + 1]))
        exit(0)
    }
    let device = try GPUDevice()
    let library = environment["EVS_LIBRARY"].map { Library(root: URL(fileURLWithPath: $0)) } ?? Library()
    let app = try App(device: device, library: library)
    app.mapPath = environment["EVS_UI_MAP"]
    app.logPath = environment["EVS_LOG"]
    app.quiet = app.mapPath != nil || app.logPath != nil
    app.run(opening: arguments.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) })
} catch {
    let text = "EVS Color could not start: \(error.localizedDescription)"
    FileHandle.standardError.write(Data((text + "\n").utf8))
    if let path = environment["EVS_LOG"] {
        try? Data((text + "\n").utf8).write(to: URL(fileURLWithPath: path))
    } else {
        _ = evs_dialog_message(nil, wide("EVS Color"), wide(text), 1, 0)
    }
    exit(1)
}
