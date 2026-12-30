import Foundation

// Nikon raw files (NEF), read by the app itself, so that a file looks the same on every
// system the app runs on. A NEF is a TIFF file: a small preview first, then a directory
// with the sensor data, and Nikon's own notes, which say how that data is packed and how
// the camera was set.

public enum NikonRawError: Error, LocalizedError, Equatable {
    /// Not a Nikon raw file.
    case notNikonRaw
    /// A Nikon raw file of a kind, or from a camera, that this decoder does not read.
    case unsupported(String)
    /// The file is cut short or its contents do not add up.
    case damaged

    public var errorDescription: String? {
        switch self {
        case .notNikonRaw: return "This is not a Nikon raw file."
        case .unsupported(let what): return "This kind of Nikon raw file is not supported: \(what)."
        case .damaged: return "The raw file is damaged or incomplete."
        }
    }
}

/// What the sensor recorded: one value for each photosite, behind a colour filter.
public struct SensorData: Equatable {
    public var width: Int
    public var height: Int
    /// Row by row from the top.
    public var values: [UInt16]
    /// The colour of the filter over each photosite of a 2 × 2 cell: 0 red, 1 green, 2 blue.
    public var pattern: [Int]
    /// The value of a photosite that received no light, and of one that is full.
    public var black: Int
    public var white: Int

    public init(width: Int, height: Int, values: [UInt16], pattern: [Int] = [0, 1, 1, 2], black: Int = 0, white: Int) {
        self.width = width
        self.height = height
        self.values = values
        self.pattern = pattern
        self.black = black
        self.white = white
    }
}

/// How the sensor data of a camera becomes a picture.
public struct NikonCamera: Equatable {
    public var name: String
    /// CIE XYZ (D65) → camera colour, from Adobe's DNG profile for the camera.
    var xyzToCamera: [Double]
    /// Photosites at each edge that the camera leaves out of its own pictures.
    var left: Int, top: Int, right: Int, bottom: Int
    /// The lowest sensitivity the sensor really has. Settings below it ("Lo") are the same
    /// exposure made darker afterwards.
    var baseISO: Double

    /// The cameras this app develops itself.
    static let known: [String: NikonCamera] = [
        "NIKON D300": NikonCamera(
            name: "Nikon D300", xyzToCamera: [0.9030, -0.1992, -0.0715, -0.8465, 1.6302, 0.2255, -0.2689, 0.3217, 0.8069],
            left: 16, top: 10, right: 48, bottom: 10, baseISO: 200),
        // The same sensor and the same colour.
        "NIKON D300S": NikonCamera(
            name: "Nikon D300S", xyzToCamera: [0.9030, -0.1992, -0.0715, -0.8465, 1.6302, 0.2255, -0.2689, 0.3217, 0.8069],
            left: 16, top: 10, right: 48, bottom: 10, baseISO: 200),
    ]

    public static func named(_ model: String) -> NikonCamera? {
        known[model.uppercased()]
    }
}

/// A Nikon raw file, taken apart but not yet decoded.
public struct NikonFile {
    public let make: String
    public let model: String
    /// How the camera was held, as EXIF numbers it: 1 upright, 3 upside down, 6 and 8 on
    /// its side.
    public let orientation: Int
    public let settings: NikonSettings

    let source: ByteSource
    let width: Int
    let height: Int
    let bits: Int
    let compression: Int
    let pattern: [Int]
    let strip: (offset: Int, length: Int)
    /// Nikon's table for unpacking the data: the starting values and, for lossy files,
    /// the curve the camera stored the values through.
    let table: (offset: Int, length: Int)?
    let previewRange: (offset: Int, length: Int)?

    /// True for a file name that should be a Nikon raw file.
    public static func hasRawExtension(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".nef")
    }

    public init(_ data: Data) throws {
        let source = ByteSource(data)
        guard let first = TIFFDirectory.first(in: source) else { throw NikonRawError.notNikonRaw }
        let make = first.string(0x010F) ?? ""
        guard make.uppercased().hasPrefix("NIKON") else { throw NikonRawError.notNikonRaw }
        self.source = source
        self.make = make
        model = first.string(0x0110) ?? ""
        let turn = first.int(0x0112) ?? 1
        orientation = (1...8).contains(turn) ? turn : 1

        // The sensor data is in the directory that is a full picture behind a colour filter.
        var candidates = [first]
        for offset in (first.ints(0x014A) ?? []).prefix(8) {
            if let sub = first.directory(at: offset) {
                candidates.append(sub)
            }
        }
        guard let raw = candidates.first(where: { $0.int(0x0106) == 32803 && ($0.int(0x00FE) ?? 0) == 0 }) else {
            throw NikonRawError.unsupported("no sensor data")
        }
        guard let w = raw.int(0x0100), let h = raw.int(0x0101), let depth = raw.int(0x0102),
              let offsets = raw.ints(0x0111), let lengths = raw.ints(0x0117) else { throw NikonRawError.damaged }
        guard !offsets.isEmpty, offsets.count == lengths.count else { throw NikonRawError.damaged }
        // Uncompressed data comes in several strips, one after the other.
        var total = 0
        for i in offsets.indices {
            guard offsets[i] == offsets[0] + total else { throw NikonRawError.unsupported("data in scattered strips") }
            total += lengths[i]
        }
        // No packing gets a photosite into less than a bit, so a file that claims a
        // large picture and holds little data is not allocated for.
        guard w >= 8, h >= 8, w <= 16384, h <= 16384, w * h <= 120_000_000, total >= w * h / 8 else { throw NikonRawError.damaged }
        guard source.slice(offsets[0], total) != nil else { throw NikonRawError.damaged }
        width = w
        height = h
        bits = depth
        compression = raw.int(0x0103) ?? 1
        strip = (offsets[0], total)
        if let cell = raw.ints(0x828E), cell.count == 4, raw.ints(0x828D) ?? [2, 2] == [2, 2], cell.allSatisfy({ (0...2).contains($0) }) {
            pattern = cell
        } else {
            pattern = [0, 1, 1, 2]
        }

        // Nikon's notes: "Nikon", a version, then a TIFF file of their own.
        var notes: TIFFDirectory?
        if let exif = first.int(0x8769).flatMap({ first.directory(at: $0) }), let note = exif.range(0x927C),
           let head = source.slice(note.offset, 6), Array(head) == Array("Nikon".utf8) + [0] {
            notes = TIFFDirectory.first(in: source, base: note.offset + 10)
        }
        settings = notes.map { NikonSettings(makerNote: $0) } ?? NikonSettings()
        table = notes?.range(0x0096)

        // The small preview the camera keeps in its notes, for a thumbnail.
        var preview: (Int, Int)?
        if let notes, let offset = notes.int(0x0011), let dir = notes.directory(at: offset),
           let start = dir.int(0x0201), let length = dir.int(0x0202), source.slice(notes.base + start, length) != nil {
            preview = (notes.base + start, length)
        }
        previewRange = preview
    }

    /// The camera, when it is one this app develops itself.
    public var camera: NikonCamera? {
        NikonCamera.named(model)
    }

    /// The camera's name as the app shows it: "Nikon D300".
    public var cameraName: String {
        CameraName.display(make: make, model: model) ?? "Nikon"
    }

    /// The small JPEG picture the camera put in the file, when there is one.
    public var preview: Data? {
        previewRange.flatMap { source.slice($0.offset, $0.length) }.map { Data($0) }
    }

    // MARK: - Unpacking

    /// The sensor's values, unpacked.
    public func sensor() throws -> SensorData {
        guard bits == 12 || bits == 14 else { throw NikonRawError.unsupported("\(bits) bits") }
        var data: SensorData
        switch compression {
        case 34713:
            data = try unpackCompressed()
        case 1:
            data = try unpackPlain()
        default:
            throw NikonRawError.unsupported("compression \(compression)")
        }
        data.pattern = pattern
        return data
    }

    /// Uncompressed: 14 bits in two bytes each, or 12 bits with two values in three bytes.
    private func unpackPlain() throws -> SensorData {
        let count = width * height
        var values = [UInt16](repeating: 0, count: count)
        let limit = UInt16((1 << bits) - 1)
        if strip.length >= count * 2 {
            let big = TIFFDirectory.first(in: source)?.bigEndian ?? true
            source.bytes.withUnsafeBufferPointer { bytes in
                var p = strip.offset
                for i in 0..<count {
                    let a = UInt16(bytes[p]), b = UInt16(bytes[p + 1])
                    values[i] = min(big ? a << 8 | b : b << 8 | a, limit)
                    p += 2
                }
            }
        } else if bits == 12, strip.length * 2 >= count * 3, width % 2 == 0 {
            source.bytes.withUnsafeBufferPointer { bytes in
                var p = strip.offset
                var i = 0
                while i < count {
                    let a = UInt16(bytes[p]), b = UInt16(bytes[p + 1]), c = UInt16(bytes[p + 2])
                    values[i] = a << 4 | b >> 4
                    values[i + 1] = (b & 15) << 8 | c
                    p += 3
                    i += 2
                }
            }
        } else {
            throw NikonRawError.unsupported("uncompressed data of an unknown layout")
        }
        return SensorData(width: width, height: height, values: values, white: Int(limit))
    }

    /// The code table of each way a camera packs the differences between neighbouring
    /// photosites: how many codes there are of each length, then what each stands for.
    static let trees: [[UInt8]] = [
        // 12-bit lossy
        [0, 1, 5, 1, 1, 1, 1, 1, 1, 2, 0, 0, 0, 0, 0, 0,
         5, 4, 3, 6, 2, 7, 1, 0, 8, 9, 11, 10, 12],
        // 12-bit lossy, lower part of the picture
        [0, 1, 5, 1, 1, 1, 1, 1, 1, 2, 0, 0, 0, 0, 0, 0,
         0x39, 0x5A, 0x38, 0x27, 0x16, 5, 4, 3, 2, 1, 0, 11, 12, 12],
        // 12-bit lossless
        [0, 1, 4, 2, 3, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         5, 4, 6, 3, 7, 2, 8, 1, 9, 0, 10, 11, 12],
        // 14-bit lossy
        [0, 1, 4, 3, 1, 1, 1, 1, 1, 2, 0, 0, 0, 0, 0, 0,
         5, 6, 4, 7, 8, 3, 9, 2, 1, 0, 10, 11, 12, 13, 14],
        // 14-bit lossy, lower part of the picture
        [0, 1, 5, 1, 1, 1, 1, 1, 1, 1, 2, 0, 0, 0, 0, 0,
         8, 0x5C, 0x4B, 0x3A, 0x29, 7, 6, 5, 4, 3, 2, 1, 0, 13, 14],
        // 14-bit lossless
        [0, 1, 4, 2, 2, 3, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0,
         7, 6, 8, 5, 9, 4, 10, 3, 11, 12, 2, 0, 1, 13, 14],
    ]

    /// For looking a code up by the next bits of the data: the code's length in the high
    /// byte, what it stands for in the low byte.
    struct CodeTable {
        var bits: Int
        var entries: [UInt16]

        init(_ tree: [UInt8]) {
            var longest = 16
            while longest > 1, tree[longest - 1] == 0 { longest -= 1 }
            bits = longest
            entries = [UInt16](repeating: 0, count: 1 << longest)
            var next = 0, symbol = 16
            for length in 1...longest {
                for _ in 0..<Int(tree[length - 1]) {
                    let value = symbol < tree.count ? tree[symbol] : 0
                    symbol += 1
                    for _ in 0..<(1 << (longest - length)) where next < entries.count {
                        entries[next] = UInt16(length) << 8 | UInt16(value)
                        next += 1
                    }
                }
            }
        }

        /// The bits and the length of the code for each thing a code can stand for.
        static func codes(_ tree: [UInt8]) -> [UInt8: (code: Int, length: Int)] {
            var out: [UInt8: (Int, Int)] = [:]
            var code = 0, symbol = 16
            for length in 1...16 {
                for _ in 0..<Int(tree[length - 1]) where symbol < tree.count {
                    if out[tree[symbol]] == nil {
                        out[tree[symbol]] = (code, length)
                    }
                    symbol += 1
                    code += 1
                }
                code <<= 1
            }
            return out
        }
    }

    /// Nikon's compression: each photosite as its difference from the one two to the left,
    /// the differences as codes of varying length. A lossy file also stores the values
    /// through a curve, with fewer steps in the bright parts.
    private func unpackCompressed() throws -> SensorData {
        guard let table, let meta = source.slice(table.offset, table.length), meta.count >= 12 else {
            throw NikonRawError.unsupported("no unpacking table")
        }
        let m = Array(meta)
        func short(_ at: Int) -> Int {
            at + 1 < m.count ? Int(m[at]) << 8 | Int(m[at + 1]) : 0
        }
        let version = (Int(m[0]), Int(m[1]))
        var at = 2
        if version.0 == 0x49 || version.1 == 0x58 {
            at += 2110
        }
        var tree = version.0 == 0x46 ? 2 : 0
        if bits == 14 {
            tree += 3
        }
        var vertical = [[short(at), short(at + 2)], [short(at + 4), short(at + 6)]]
        at += 8
        var top = (1 << bits) & 0x7FFF
        let points = short(at)
        at += 2
        var curve = [UInt16](repeating: 0, count: 0x10000)
        for i in 0..<curve.count {
            curve[i] = UInt16(i)
        }
        var split = 0
        let step = points > 1 ? top / (points - 1) : 0
        if version.0 == 0x44, version.1 == 0x20, step > 0 {
            // The curve is given at every `step` values and is straight in between.
            for i in 0..<points where i * step < curve.count {
                curve[i * step] = UInt16(truncatingIfNeeded: short(at + i * 2))
            }
            for i in 0..<top {
                let low = i - i % step
                guard low + step < curve.count else { break }
                curve[i] = UInt16((Int(curve[low]) * (step - i % step) + Int(curve[low + step]) * (i % step)) / step)
            }
            split = short(562)
        } else if version.0 != 0x46, points <= 0x4001 {
            top = points
            for i in 0..<points {
                curve[i] = UInt16(truncatingIfNeeded: short(at + i * 2))
            }
        }
        while top > 2, curve[top - 2] == curve[top - 1] {
            top -= 1
        }
        let white = Int(curve[max(top - 1, 0)])

        var values = [UInt16](repeating: 0, count: width * height)
        var failed = false
        let w = width, h = height
        var codes = CodeTable(NikonFile.trees[tree])
        var floor = 0
        source.bytes.withUnsafeBufferPointer { bytes in
            values.withUnsafeMutableBufferPointer { out in
                curve.withUnsafeBufferPointer { curve in
                    var p = strip.offset
                    let end = strip.offset + strip.length
                    // Bits waiting to be read, the next one highest.
                    var buffer: UInt64 = 0
                    var waiting = 0
                    var past = 0
                    var horizontal = [0, 0]
                    for row in 0..<h {
                        if split > 0, row == split {
                            codes = CodeTable(NikonFile.trees[tree + 1])
                            floor = 16
                            top += 32
                        }
                        codes.entries.withUnsafeBufferPointer { entries in
                            let codeBits = codes.bits
                            for col in 0..<w {
                                while waiting <= 56 {
                                    if p < end {
                                        buffer = buffer << 8 | UInt64(bytes[p])
                                        p += 1
                                    } else {
                                        buffer <<= 8
                                        past += 1
                                    }
                                    waiting += 8
                                }
                                let entry = Int(entries[Int(buffer >> UInt64(waiting - codeBits)) & ((1 << codeBits) - 1)])
                                waiting -= entry >> 8
                                let length = entry & 15, shift = (entry & 0xFF) >> 4
                                var difference = 0
                                if length > 0 {
                                    let count = length - shift
                                    var read = 0
                                    if count > 0 {
                                        read = Int(buffer >> UInt64(waiting - count)) & ((1 << count) - 1)
                                        waiting -= count
                                    }
                                    difference = (((read << 1) + 1) << shift) >> 1
                                    if difference & (1 << (length - 1)) == 0 {
                                        difference -= (1 << length) - (shift == 0 ? 1 : 0)
                                    }
                                }
                                var value: Int
                                if col < 2 {
                                    vertical[row & 1][col] = (vertical[row & 1][col] + difference) & 0xFFFF
                                    value = vertical[row & 1][col]
                                    horizontal[col] = value
                                } else {
                                    horizontal[col & 1] = (horizontal[col & 1] + difference) & 0xFFFF
                                    value = horizontal[col & 1]
                                }
                                if (value + floor) & 0xFFFF >= top {
                                    failed = true
                                }
                                // As a signed 16-bit number, held to the range of the curve.
                                if value >= 0x8000 {
                                    value = 0
                                } else if value > 0x3FFF {
                                    value = 0x3FFF
                                }
                                out[row * w + col] = curve[value]
                            }
                        }
                    }
                    if past > 16 {
                        failed = true
                    }
                }
            }
        }
        if failed {
            throw NikonRawError.damaged
        }
        return SensorData(width: width, height: height, values: values, white: white)
    }
}

// MARK: - Writing

/// Writes a Nikon raw file from sensor values, losslessly, the way a D300 packs it. For
/// tests and for the sample generator: neither can carry a photograph around.
public enum NikonRawWriter {
    /// - Parameters:
    ///   - sensor: 12 or 14 bits per photosite, by its `white`.
    ///   - model: as the camera writes it, e.g. "NIKON D300".
    ///   - orientation: as EXIF numbers it.
    public static func file(sensor: SensorData, model: String = "NIKON D300", settings: NikonSettings = NikonSettings(),
                            orientation: Int = 1) -> Data {
        let bits = sensor.white > 4095 ? 14 : 12
        let strip = pack(sensor, bits: bits)

        // Nikon's notes.
        var control = [UInt8](repeating: 0, count: 58)
        control.replaceSubrange(0..<4, with: Array("0100".utf8))
        let named = (settings.pictureControl ?? .standard).nikonName
        let shown = Array((settings.pictureControlName ?? named.name).utf8.prefix(19))
        control.replaceSubrange(4..<(4 + shown.count), with: shown)
        let base = Array(named.name.utf8)
        control.replaceSubrange(24..<(24 + base.count), with: base)
        control[48] = 0
        for i in 49...54 { control[i] = 0x80 }
        control[55] = UInt8(named.filter)
        control[56] = named.filter == 0xFF ? 0xFF : 0x80
        control[57] = 0xFF
        let iso = settings.iso ?? 200
        let isoStep = UInt8(min(max((12 * (log2(iso / 100) + 5)).rounded(), 1), 255))
        var isoInfo = [UInt8](repeating: 0, count: 14)
        isoInfo[0] = isoStep
        isoInfo[6] = isoStep
        // Lossless: the two bytes that say so, the values the differences start from, and
        // a curve of no points.
        let start = 1 << (bits - 1)
        let table: [UInt8] = [0x46, 0x30] + (0..<4).flatMap { _ in TIFFWriter.be16(start) } + TIFFWriter.be16(0)
        let red = Int(((settings.whiteBalanceRed ?? 2) * 256).rounded())
        let blue = Int(((settings.whiteBalanceBlue ?? 1.5) * 256).rounded())
        let noteFields: [(tag: Int, value: TIFFWriter.Value)] = [
            (0x000C, .rationals([(red, 256), (blue, 256), (256, 256), (256, 256)])),
            (0x0022, .shorts([(settings.activeDLighting ?? .off).rawValue])),
            (0x0023, .bytes(control)),
            (0x0025, .bytes(isoInfo)),
            (0x0093, .shorts([3])),
            (0x0096, .bytes(table)),
        ]
        let note: [UInt8] = Array("Nikon".utf8) + [0, 2, 0x10, 0, 0] + [0x4D, 0x4D, 0, 42] + TIFFWriter.be32(8)
            + TIFFWriter.directory(noteFields, at: 8)

        // The file: header, first directory, the EXIF directory with the notes, the
        // directory of the sensor data, the data. Sizes do not depend on the offsets
        // written, so lay it out once with none to find them.
        func build(exifAt: Int, rawAt: Int, stripAt: Int) -> (first: [UInt8], exif: [UInt8], raw: [UInt8]) {
            let first = TIFFWriter.directory([
                (0x00FE, .longs([1])),
                (0x010F, .text("NIKON CORPORATION")),
                (0x0110, .text(model)),
                (0x0112, .shorts([orientation])),
                (0x014A, .longs([rawAt])),
                (0x8769, .longs([exifAt])),
            ], at: 8)
            let exif = TIFFWriter.directory([(0x927C, .bytes(note))], at: exifAt)
            let raw = TIFFWriter.directory([
                (0x00FE, .longs([0])),
                (0x0100, .longs([sensor.width])),
                (0x0101, .longs([sensor.height])),
                (0x0102, .shorts([bits])),
                (0x0103, .shorts([34713])),
                (0x0106, .shorts([32803])),
                (0x0111, .longs([stripAt])),
                (0x0115, .shorts([1])),
                (0x0116, .longs([sensor.height])),
                (0x0117, .longs([strip.count])),
                (0x828D, .shorts([2, 2])),
                (0x828E, .bytes(sensor.pattern.map { UInt8($0) })),
            ], at: rawAt)
            return (first, exif, raw)
        }
        let sizes = build(exifAt: 0, rawAt: 0, stripAt: 0)
        let exifAt = 8 + sizes.first.count
        let rawAt = exifAt + sizes.exif.count
        let stripAt = rawAt + sizes.raw.count
        let parts = build(exifAt: exifAt, rawAt: rawAt, stripAt: stripAt)
        var out: [UInt8] = [0x4D, 0x4D, 0, 42] + TIFFWriter.be32(8)
        out += parts.first + parts.exif + parts.raw + strip
        return Data(out)
    }

    /// What the sensor of `camera` would have recorded of a scene: the reverse of
    /// `RawDevelop.picture`.
    ///
    /// - Parameter scene: linear light in Rec.709 primaries, mid grey at 0.18, for the
    ///   photosite at a column and a row.
    public static func sensor(width: Int, height: Int, camera: NikonCamera, red: Double = 2, blue: Double = 1.5,
                              bits: Int = 14, scene: (Int, Int) -> Vec3) -> SensorData {
        let white = (1 << bits) - 1
        let full = Double(white) * RawDevelop.fullWell / Double(RawDevelop.sceneWhite)
        let toCamera = camera.rec709ToCamera
        let gains = [red, 1, blue]
        let pattern = [0, 1, 1, 2]
        var values = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = scene(x, y)
                let colour = pattern[(y & 1) * 2 + (x & 1)]
                let light = toCamera[colour, 0] * Double(c.x) + toCamera[colour, 1] * Double(c.y) + toCamera[colour, 2] * Double(c.z)
                values[y * width + x] = UInt16(min(max((light * full / gains[colour]).rounded(), 0), Double(white)))
            }
        }
        return SensorData(width: width, height: height, values: values, pattern: pattern, white: white)
    }

    /// Nikon's lossless packing of sensor values.
    static func pack(_ sensor: SensorData, bits: Int) -> [UInt8] {
        let codes = NikonFile.CodeTable.codes(NikonFile.trees[bits == 14 ? 5 : 2])
        var out: [UInt8] = []
        out.reserveCapacity(sensor.values.count * 2)
        var buffer: UInt64 = 0
        var held = 0
        func put(_ value: Int, _ count: Int) {
            guard count > 0 else { return }
            buffer = buffer << UInt64(count) | UInt64(value & ((1 << count) - 1))
            held += count
            while held >= 8 {
                out.append(UInt8(truncatingIfNeeded: buffer >> UInt64(held - 8)))
                held -= 8
            }
        }
        let start = 1 << (bits - 1)
        var vertical = [[start, start], [start, start]]
        var horizontal = [0, 0]
        for row in 0..<sensor.height {
            for col in 0..<sensor.width {
                let value = Int(sensor.values[row * sensor.width + col])
                let previous = col < 2 ? vertical[row & 1][col] : horizontal[col & 1]
                let difference = value - previous
                if col < 2 {
                    vertical[row & 1][col] = value
                }
                horizontal[col & 1] = value
                // As in a JPEG file: the number of bits, then the bits, a negative number
                // counted up from the lowest of that length.
                var length = 0
                while abs(difference) >> length != 0 { length += 1 }
                guard let code = codes[UInt8(length)] else { continue }
                put(code.code, code.length)
                put(difference >= 0 ? difference : difference + (1 << length) - 1, length)
            }
        }
        if held > 0 {
            put(0, 8 - held)
        }
        return out
    }
}

/// Camera names as the app shows them and keys what it remembers by.
public enum CameraName {
    /// A name from what a file says about its make and model: "FUJIFILM X-T4",
    /// "GoPro HERO12 Black", "Nikon D300".
    public static func display(make: String?, model: String?) -> String? {
        let make = make?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var model = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Nikon writes "NIKON CORPORATION" and "NIKON D300".
        if make.uppercased().hasPrefix("NIKON") {
            if model.uppercased().hasPrefix("NIKON") {
                model = String(model.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            }
            return model.isEmpty ? "Nikon" : "Nikon " + model
        }
        if !model.isEmpty {
            if make.isEmpty || model.lowercased().hasPrefix(make.lowercased()) { return model }
            return make + " " + model
        }
        return make.isEmpty ? nil : make
    }

    /// Cameras that write no make or model into their video files can still be told
    /// apart by how they name them. `name` is the file's name without its ending.
    public static func fromFileName(_ name: String) -> String? {
        let upper = name.uppercased()
        func digits(after prefix: String) -> Bool {
            guard upper.hasPrefix(prefix) else { return false }
            let rest = upper.dropFirst(prefix.count)
            return rest.count >= 4 && rest.allSatisfy { $0.isNumber }
        }
        for prefix in ["GX", "GH", "GOPR", "GP", "GL", "GS"] where digits(after: prefix) {
            return "GoPro"
        }
        if digits(after: "DSCF") { return "FUJIFILM" }
        return nil
    }

    /// What input settings are remembered under. A camera's raw files have their own
    /// entry: they need a different profile from its JPEG files and its video.
    public static func memoryKey(camera: String, raw: Bool) -> String {
        raw ? camera + " RAW" : camera
    }
}
