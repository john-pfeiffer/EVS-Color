import Dispatch
import Foundation

/// A raw file made into a picture: linear light in Rec.709 primaries with mid grey at
/// 0.18, upright, cropped as the camera crops its own pictures. Not yet a picture for a
/// screen: a Picture Control or a conversion LUT does that.
public struct DevelopedPicture {
    public var width: Int
    public var height: Int
    /// Red, green, blue and alpha (1) as half floats, row by row from the top.
    public var pixels: [UInt16]

    public func pixel(_ x: Int, _ y: Int) -> Vec3 {
        let i = (y * width + x) * 4
        return Vec3(HalfFloat.toFloat(pixels[i]), HalfFloat.toFloat(pixels[i + 1]), HalfFloat.toFloat(pixels[i + 2]))
    }
}

public enum RawDevelop {
    /// What a full photosite comes out as. The camera puts mid grey 3.6 stops under it.
    public static let sceneWhite: Float = 2.2267
    /// The share of the file's largest value at which a D300 photosite is full. The
    /// sensor stops a little short of the top, by an amount that changes with ISO.
    static let fullWell = 15200.0 / 16383.0

    /// The sensor's values as a picture.
    ///
    /// - Parameters:
    ///   - red, blue: gain of red and of blue for the white balance, with green at 1.
    ///   - sharpen: 0 for none, 1 for the usual light sharpening.
    public static func picture(sensor: SensorData, camera: NikonCamera, red: Double, blue: Double,
                               orientation: Int = 1, sharpen: Float = 1) -> DevelopedPicture {
        let w = sensor.width, h = sensor.height
        let pattern = sensor.pattern
        // White balance, with the weakest channel at 1.
        var gains = [max(red, 0.01), 1, max(blue, 0.01)]
        let least = gains.min() ?? 1
        gains = gains.map { $0 / least }
        let black = Float(sensor.black)
        let full = Float(Double(sensor.white - sensor.black) * fullWell)
        let scale = [Float(gains[0]) / full, Float(gains[1]) / full, Float(gains[2]) / full]

        let bands = max(1, min(h / 64, 16))
        func rows(_ body: @escaping (Int, Int) -> Void) {
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                body(h * band / bands, h * (band + 1) / bands)
            }
        }
        // Reflecting at the edges keeps a photosite's colour.
        @inline(__always) func inside(_ i: Int, _ n: Int) -> Int {
            i < 0 ? -i : (i >= n ? 2 * (n - 1) - i : i)
        }

        // 1. Each photosite's own colour, 1 = a full green photosite. Red and blue go
        // higher: they are multiplied up for the white balance.
        var mosaic = [Float](repeating: 0, count: w * h)
        mosaic.withUnsafeMutableBufferPointer { out in
            sensor.values.withUnsafeBufferPointer { values in
                let out = UnsafeMutablePointer<Float>(out.baseAddress!)
                let values = UnsafePointer<UInt16>(values.baseAddress!)
                rows { from, to in
                    for y in from..<to {
                        let rowPattern = (y & 1) * 2
                        for x in 0..<w {
                            let v = (Float(values[y * w + x]) - black) * scale[pattern[rowPattern + (x & 1)]]
                            out[y * w + x] = max(v, 0)
                        }
                    }
                }
            }
        }

        // 2. Green everywhere. Where the photosite is red or blue, green comes from the
        // neighbours along the direction in which the picture changes least, corrected
        // by how the photosite's own colour bends there.
        var green = [Float](repeating: 0, count: w * h)
        green.withUnsafeMutableBufferPointer { out in
            mosaic.withUnsafeBufferPointer { m in
                let out = UnsafeMutablePointer<Float>(out.baseAddress!)
                let m = UnsafePointer<Float>(m.baseAddress!)
                rows { from, to in
                    for y in from..<to {
                        let rowPattern = (y & 1) * 2
                        let up1 = inside(y - 1, h) * w, up2 = inside(y - 2, h) * w
                        let down1 = inside(y + 1, h) * w, down2 = inside(y + 2, h) * w
                        let row = y * w
                        for x in 0..<w {
                            let c = m[row + x]
                            if pattern[rowPattern + (x & 1)] == 1 {
                                out[row + x] = c
                                continue
                            }
                            let l1 = inside(x - 1, w), l2 = inside(x - 2, w), r1 = inside(x + 1, w), r2 = inside(x + 2, w)
                            let gl = m[row + l1], gr = m[row + r1], gu = m[up1 + x], gd = m[down1 + x]
                            let bendH = 2 * c - m[row + l2] - m[row + r2]
                            let bendV = 2 * c - m[up2 + x] - m[down2 + x]
                            let across = (gl + gr) * 0.5 + bendH * 0.25
                            let along = (gu + gd) * 0.5 + bendV * 0.25
                            let changeH = abs(gl - gr) + abs(bendH) + 1e-5
                            let changeV = abs(gu - gd) + abs(bendV) + 1e-5
                            // Squared, so that a clear edge decides and flat areas average.
                            let weightH = 1 / (changeH * changeH), weightV = 1 / (changeV * changeV)
                            let g = (across * weightH + along * weightV) / (weightH + weightV)
                            // Never outside what the four neighbours span.
                            out[row + x] = min(max(g, min(min(gl, gr), min(gu, gd))), max(max(gl, gr), max(gu, gd)))
                        }
                    }
                }
            }
        }

        // 3. Red and blue from how they differ from green nearby, then the camera's
        // colour into Rec.709.
        let toRGB = camera.cameraToRec709
        var m00 = Float(toRGB[0, 0]), m01 = Float(toRGB[0, 1]), m02 = Float(toRGB[0, 2])
        var m10 = Float(toRGB[1, 0]), m11 = Float(toRGB[1, 1]), m12 = Float(toRGB[1, 2])
        var m20 = Float(toRGB[2, 0]), m21 = Float(toRGB[2, 1]), m22 = Float(toRGB[2, 2])
        let white = sceneWhite
        m00 *= white; m01 *= white; m02 *= white
        m10 *= white; m11 *= white; m12 *= white
        m20 *= white; m21 *= white; m22 *= white
        var rgb = [Float](repeating: 0, count: w * h * 3)
        rgb.withUnsafeMutableBufferPointer { out in
            mosaic.withUnsafeBufferPointer { m in
                green.withUnsafeBufferPointer { g in
                    let out = UnsafeMutablePointer<Float>(out.baseAddress!)
                    let m = UnsafePointer<Float>(m.baseAddress!)
                    let g = UnsafePointer<Float>(g.baseAddress!)
                    rows { from, to in
                        for y in from..<to {
                            let rowPattern = (y & 1) * 2
                            let up = inside(y - 1, h) * w, down = inside(y + 1, h) * w
                            let row = y * w
                            for x in 0..<w {
                                let l = inside(x - 1, w), r = inside(x + 1, w)
                                let here = pattern[rowPattern + (x & 1)]
                                let gv = g[row + x]
                                var red: Float, blue: Float
                                if here == 1 {
                                    // Its row holds one colour, its column the other.
                                    let beside = (m[row + l] - g[row + l] + m[row + r] - g[row + r]) * 0.5
                                    let above = (m[up + x] - g[up + x] + m[down + x] - g[down + x]) * 0.5
                                    if pattern[rowPattern + ((x + 1) & 1)] == 0 {
                                        red = gv + beside
                                        blue = gv + above
                                    } else {
                                        red = gv + above
                                        blue = gv + beside
                                    }
                                } else {
                                    // The other colour is at the four corners.
                                    let corners = (m[up + l] - g[up + l] + m[up + r] - g[up + r]
                                        + m[down + l] - g[down + l] + m[down + r] - g[down + r]) * 0.25
                                    if here == 0 {
                                        red = m[row + x]
                                        blue = gv + corners
                                    } else {
                                        blue = m[row + x]
                                        red = gv + corners
                                    }
                                }
                                red = max(red, 0)
                                blue = max(blue, 0)
                                // A full green photosite says only "at least this much".
                                // Left as it is, a burnt-out window would be pink as soon
                                // as the exposure is brought down, so green follows red
                                // and blue there. Colour that was recorded is kept.
                                var gOut = gv
                                if gv > 0.9 {
                                    let t = min((gv - 0.9) * 10, 1)
                                    gOut += (max(gv, (red + blue) * 0.5) - gv) * t * t * (3 - 2 * t)
                                }
                                let o = (row + x) * 3
                                out[o] = m00 * red + m01 * gOut + m02 * blue
                                out[o + 1] = m10 * red + m11 * gOut + m12 * blue
                                out[o + 2] = m20 * red + m21 * gOut + m22 * blue
                            }
                        }
                    }
                }
            }
        }
        mosaic = []

        // 4. A light sharpening of brightness, as every camera does to make up for the
        // filter in front of its sensor. Brightness is in `green`, as its square root, so
        // that dark and bright edges are treated alike.
        if sharpen > 0 {
            green.withUnsafeMutableBufferPointer { out in
                rgb.withUnsafeBufferPointer { c in
                    let out = UnsafeMutablePointer<Float>(out.baseAddress!)
                    let c = UnsafePointer<Float>(c.baseAddress!)
                    rows { from, to in
                        for i in (from * w)..<(to * w) {
                            let y = 0.2126 * c[i * 3] + 0.7152 * c[i * 3 + 1] + 0.0722 * c[i * 3 + 2]
                            out[i] = max(y, 0).squareRoot()
                        }
                    }
                }
            }
        }

        // 5. Cropped as the camera crops, turned upright, as half floats.
        let left = min(camera.left, w / 4), top = min(camera.top, h / 4)
        let cw = max(w - left - min(camera.right, w / 4), 1), ch = max(h - top - min(camera.bottom, h / 4), 1)
        let turned = orientation == 6 || orientation == 8
        let ow = turned ? ch : cw, oh = turned ? cw : ch
        var pixels = [UInt16](repeating: 0, count: ow * oh * 4)
        let one = HalfFloat.fromFloat(1)
        let amount = 0.6 * sharpen
        let outBands = max(1, min(oh / 64, 16))
        pixels.withUnsafeMutableBufferPointer { out in
            rgb.withUnsafeBufferPointer { c in
                green.withUnsafeBufferPointer { luma in
                    let out = UnsafeMutablePointer<UInt16>(out.baseAddress!)
                    let c = UnsafePointer<Float>(c.baseAddress!)
                    let luma = UnsafePointer<Float>(luma.baseAddress!)
                    DispatchQueue.concurrentPerform(iterations: outBands) { band in
                        for oy in (oh * band / outBands)..<(oh * (band + 1) / outBands) {
                            for ox in 0..<ow {
                                // Where this pixel is on the sensor.
                                var x = ox, y = oy
                                switch orientation {
                                case 3: x = cw - 1 - ox; y = ch - 1 - oy
                                case 6: x = oy; y = ch - 1 - ox
                                case 8: x = cw - 1 - oy; y = ox
                                default: break
                                }
                                x += left
                                y += top
                                let i = y * w + x
                                var r = c[i * 3], g = c[i * 3 + 1], b = c[i * 3 + 2]
                                if amount > 0 {
                                    let x0 = inside(x - 1, w), x1 = inside(x + 1, w)
                                    let y0 = inside(y - 1, h) * w, y1 = inside(y + 1, h) * w, yc = y * w
                                    let centre = luma[i]
                                    let around = (luma[yc + x0] + luma[yc + x1] + luma[y0 + x] + luma[y1 + x]) * 0.125
                                        + (luma[y0 + x0] + luma[y0 + x1] + luma[y1 + x0] + luma[y1 + x1]) * 0.0625
                                        + centre * 0.25
                                    if centre > 1e-4 {
                                        // Held, so that a single bright or dark photosite is not made worse.
                                        let sharper = min(max(centre + (centre - around) * amount, centre * 0.7), centre * 1.4)
                                        let gain = (sharper * sharper) / (centre * centre)
                                        r *= gain
                                        g *= gain
                                        b *= gain
                                    }
                                }
                                let o = (oy * ow + ox) * 4
                                out[o] = HalfFloat.fromFloat(r)
                                out[o + 1] = HalfFloat.fromFloat(g)
                                out[o + 2] = HalfFloat.fromFloat(b)
                                out[o + 3] = one
                            }
                        }
                    }
                }
            }
        }
        return DevelopedPicture(width: ow, height: oh, pixels: pixels)
    }
}

extension NikonCamera {
    /// Camera colour, white balanced, → linear Rec.709. Each colour of the sensor is
    /// first scaled so that white stays white, as raw converters do.
    var cameraToRec709: Mat3 {
        rec709ToCamera.inverse
    }

    var rec709ToCamera: Mat3 {
        let toCamera = Mat3(xyzToCamera) * ColorMath.rgbToXYZ(.rec709)
        var rows: [Double] = []
        for r in 0..<3 {
            let sum = toCamera[r, 0] + toCamera[r, 1] + toCamera[r, 2]
            for c in 0..<3 {
                rows.append(toCamera[r, c] / sum)
            }
        }
        return Mat3(rows)
    }
}

extension NikonFile {
    /// True when the app develops this file itself: a camera it knows, packed in a way
    /// it reads.
    public var canDevelop: Bool {
        camera != nil && (bits == 12 || bits == 14) && (compression == 1 || compression == 34713)
    }

    /// The picture, with the white balance the camera chose.
    public func develop(sharpen: Float = 1) throws -> DevelopedPicture {
        guard let camera else { throw NikonRawError.unsupported(model) }
        let data = try sensor()
        return RawDevelop.picture(sensor: data, camera: camera, red: settings.whiteBalanceRed ?? 2,
                                  blue: settings.whiteBalanceBlue ?? 1.5, orientation: orientation, sharpen: sharpen)
    }
}

/// A small picture for a list of files.
public struct RawThumbnail {
    public var width: Int
    public var height: Int
    /// Red, green, blue and alpha (255), a byte each, row by row from the top.
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

extension NikonFile {
    /// A small picture of the file as it opens in the app: through the Picture Control
    /// the camera was set to, upright. Made from the sensor's values, so it needs
    /// nothing but this file.
    public func thumbnail(maxSize: Int = 320) throws -> RawThumbnail {
        guard let camera else { throw NikonRawError.unsupported(model) }
        let data = try sensor()
        let control = settings.pictureControl ?? .standard
        var gains = [max(settings.whiteBalanceRed ?? 2, 0.01), 1, max(settings.whiteBalanceBlue ?? 1.5, 0.01)]
        let least = gains.min() ?? 1
        gains = gains.map { $0 / least }
        let full = Double(data.white - data.black) * RawDevelop.fullWell
        let toRGB = camera.cameraToRec709

        // One pixel from every block of photosites, each colour averaged over the block.
        let left = min(camera.left, data.width / 4), top = min(camera.top, data.height / 4)
        let cw = max(data.width - left - min(camera.right, data.width / 4), 2)
        let ch = max(data.height - top - min(camera.bottom, data.height / 4), 2)
        let block = max(2, ((max(cw, ch) + maxSize - 1) / max(maxSize, 1) + 1) / 2 * 2)
        let tw = max(cw / block, 1), th = max(ch / block, 1)
        let turned = orientation == 6 || orientation == 8
        let ow = turned ? th : tw, oh = turned ? tw : th
        var pixels = [UInt8](repeating: 255, count: ow * oh * 4)
        for oy in 0..<oh {
            for ox in 0..<ow {
                var x = ox, y = oy
                switch orientation {
                case 3: x = tw - 1 - ox; y = th - 1 - oy
                case 6: x = oy; y = th - 1 - ox
                case 8: x = tw - 1 - oy; y = ox
                default: break
                }
                var sums = [0.0, 0.0, 0.0], counts = [0.0, 0.0, 0.0]
                let x0 = left + x * block, y0 = top + y * block
                for sy in y0..<min(y0 + block, data.height) {
                    for sx in x0..<min(x0 + block, data.width) {
                        let colour = data.pattern[(sy & 1) * 2 + (sx & 1)]
                        sums[colour] += Double(Int(data.values[sy * data.width + sx]) - data.black)
                        counts[colour] += 1
                    }
                }
                let r = sums[0] / max(counts[0], 1) * gains[0] / full
                let g = sums[1] / max(counts[1], 1) * gains[1] / full
                let b = sums[2] / max(counts[2], 1) * gains[2] / full
                let white = Double(RawDevelop.sceneWhite)
                let scene = Vec3(
                    Float((toRGB[0, 0] * r + toRGB[0, 1] * g + toRGB[0, 2] * b) * white),
                    Float((toRGB[1, 0] * r + toRGB[1, 1] * g + toRGB[1, 2] * b) * white),
                    Float((toRGB[2, 0] * r + toRGB[2, 1] * g + toRGB[2, 2] * b) * white))
                let c = control.render(scene)
                let o = (oy * ow + ox) * 4
                pixels[o] = UInt8((c.x * 255).rounded())
                pixels[o + 1] = UInt8((c.y * 255).rounded())
                pixels[o + 2] = UInt8((c.z * 255).rounded())
            }
        }
        return RawThumbnail(width: ow, height: oh, pixels: pixels)
    }
}
