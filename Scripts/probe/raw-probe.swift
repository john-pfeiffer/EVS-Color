// Temporary: reports how Apple's raw decoder treats a file, for calibrating the raw profile.
import CoreImage
import Foundation
import ImageIO

setvbuf(stdout, nil, _IOLBF, 0)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let cols = 64, rows = 42

func describe(_ v: Any?) -> String {
    guard let v else { return "nil" }
    if let d = v as? Data { return "Data(\(d.count))" }
    if v is CIImage { return "CIImage" }
    let s = "\(v)"
    return s.count > 300 ? String(s.prefix(300)) + "…" : s
}

if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
    print("PROBE source type", CGImageSourceGetType(src) as Any, "count", CGImageSourceGetCount(src))
    if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
        print("PROBE source keys", props.keys.sorted())
        for (k, v) in props.sorted(by: { $0.key < $1.key }) {
            if let d = v as? [String: Any] {
                print("PROBE source dict", k, d.keys.sorted())
                if k.contains("Nikon") || k.contains("TIFF") {
                    for (kk, vv) in d.sorted(by: { $0.key < $1.key }) where !kk.lowercased().contains("serial") {
                        print("PROBE   ", k, kk, "=", describe(vv))
                    }
                }
            } else {
                print("PROBE source", k, "=", describe(v))
            }
        }
    }
}

func makeFilter() -> CIRAWFilter {
    guard let f = CIRAWFilter(imageURL: url) else {
        print("PROBE no raw filter")
        exit(1)
    }
    return f
}

let first = makeFilter()
print("PROBE inputKeys", first.inputKeys)
for key in first.inputKeys where key != "inputImage" {
    print("PROBE input", key, "=", describe(first.value(forKey: key)))
}
print("PROBE outputKeys", first.outputKeys)
print("PROBE nativeSize", first.nativeSize, "orientation", first.orientation.rawValue)
print("PROBE decoder", first.decoderVersion.rawValue, "supported", first.supportedDecoderVersions.map(\.rawValue))
print("PROBE baselineExposure", first.baselineExposure, "boost", first.boostAmount, "boostShadow", first.boostShadowAmount,
      "exposure", first.exposure, "shadowBias", first.shadowBias, "edr", first.extendedDynamicRangeAmount,
      "gamutMap", first.isGamutMappingEnabled)
print("PROBE neutral", first.neutralTemperature, first.neutralTint, first.neutralChromaticity)
print("PROBE supported: contrast", first.isContrastSupported, "detail", first.isDetailSupported,
      "sharpness", first.isSharpnessSupported, "localTone", first.isLocalToneMapSupported,
      "lumaNR", first.isLuminanceNoiseReductionSupported, "colorNR", first.isColorNoiseReductionSupported,
      "moire", first.isMoireReductionSupported, "lens", first.isLensCorrectionSupported)
print("PROBE amounts: contrast", first.contrastAmount, "detail", first.detailAmount, "sharpness", first.sharpnessAmount,
      "localTone", first.localToneMapAmount, "lumaNR", first.luminanceNoiseReductionAmount,
      "colorNR", first.colorNoiseReductionAmount, "moire", first.moireReductionAmount, "lensOn", first.isLensCorrectionEnabled)

let context = CIContext(options: [.cacheIntermediates: false])
let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

func report(_ name: String, _ configure: (CIRAWFilter) -> Void) {
    let f = makeFilter()
    configure(f)
    guard var img = f.outputImage else {
        print("PROBE", name, "no output")
        return
    }
    let started = Date()
    let extent = img.extent.integral
    img = img.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    let w = Int(extent.width), h = Int(extent.height)
    var px = [Float](repeating: 0, count: w * h * 4)
    px.withUnsafeMutableBytes { raw in
        context.render(img, toBitmap: raw.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .RGBAf, colorSpace: linear)
    }
    let took = Date().timeIntervalSince(started)
    var sums = [Double](repeating: 0, count: cols * rows * 3)
    var counts = [Double](repeating: 0, count: cols * rows)
    var mx: [Float] = [-1e9, -1e9, -1e9], mn: [Float] = [1e9, 1e9, 1e9]
    var over = [0, 0, 0]
    var hist = [[Int]](repeating: [Int](repeating: 0, count: 64), count: 3)
    for y in 0..<h {
        let gy = min(y * rows / h, rows - 1)
        for x in 0..<w {
            let gx = min(x * cols / w, cols - 1)
            let i = (y * w + x) * 4
            let cell = gy * cols + gx
            counts[cell] += 1
            for c in 0..<3 {
                let v = px[i + c]
                sums[cell * 3 + c] += Double(v)
                if v > mx[c] { mx[c] = v }
                if v < mn[c] { mn[c] = v }
                if v > 1 { over[c] += 1 }
                // Histogram of the top of the range: 0.5 … 8.5 in steps of 1/8.
                let bin = Int((v - 0.5) * 8)
                if bin >= 0 { hist[c][min(bin, 63)] += 1 }
            }
        }
    }
    print("PROBE render", name, "size", w, h, "seconds", String(format: "%.2f", took), "max", mx, "min", mn, "over1", over)
    for c in 0..<3 {
        print("PROBE hist", name, c, hist[c].map(String.init).joined(separator: " "))
    }
    for gy in 0..<rows {
        var line = ""
        for gx in 0..<cols {
            let cell = gy * cols + gx
            for c in 0..<3 {
                line += String(Int((sums[cell * 3 + c] / max(counts[cell], 1) * 100000).rounded())) + " "
            }
        }
        print("PROBE grid", name, gy, line)
    }
}

report("default") { _ in }
report("boost0") { $0.boostAmount = 0 }
report("boost0_nogm") { $0.boostAmount = 0; $0.isGamutMappingEnabled = false }
report("boost0_sb0") { $0.boostAmount = 0; $0.boostShadowAmount = 0 }
report("boost0_edr1") { $0.boostAmount = 0; $0.extendedDynamicRangeAmount = 1 }
report("boost0_edr2") { $0.boostAmount = 0; $0.extendedDynamicRangeAmount = 2 }
report("default_edr2") { $0.extendedDynamicRangeAmount = 2 }
report("boost0_base0") { $0.boostAmount = 0; $0.baselineExposure = 0 }
report("boost0_expm2") { $0.boostAmount = 0; $0.exposure = -2 }
report("boost0_expm2_edr2") { $0.boostAmount = 0; $0.exposure = -2; $0.extendedDynamicRangeAmount = 2 }
report("boost0_clean") {
    $0.boostAmount = 0
    $0.isGamutMappingEnabled = false
    $0.luminanceNoiseReductionAmount = 0
    $0.colorNoiseReductionAmount = 0
    $0.sharpnessAmount = 0
}
print("PROBE done")
