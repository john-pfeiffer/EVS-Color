import Foundation

public enum CubeLUTError: Error, LocalizedError, Equatable {
    case empty
    case missingSize
    case unsupportedSize(Int)
    case wrongEntryCount(expected: Int, found: Int)
    case shaperNotSupported
    case malformed(line: Int)

    public var errorDescription: String? {
        switch self {
        case .empty: return "The LUT file is empty."
        case .missingSize: return "The LUT file has no LUT_3D_SIZE or LUT_1D_SIZE line."
        case .unsupportedSize(let n): return "LUT size \(n) is not supported (2–129 for 3D LUTs)."
        case .wrongEntryCount(let expected, let found):
            return "The LUT should have \(expected) entries but has \(found)."
        case .shaperNotSupported:
            return "LUTs that combine a 1D shaper with a 3D table are not supported yet."
        case .malformed(let line): return "The LUT file could not be read (line \(line))."
        }
    }
}

/// A 3D colour lookup table in the `.cube` layout: red changes fastest, then green,
/// then blue. 1D `.cube` files are baked into a 3D table on load.
public struct CubeLUT: Equatable {
    public var title: String
    /// Lattice points per axis.
    public var size: Int
    public var domainMin: Vec3
    public var domainMax: Vec3
    /// `size³ × 3` floats, RGB triples.
    public var data: [Float]

    public init(title: String = "", size: Int, domainMin: Vec3 = Vec3(repeating: 0),
                domainMax: Vec3 = Vec3(repeating: 1), data: [Float]) {
        precondition(data.count == size * size * size * 3)
        self.title = title
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.data = data
    }

    public static let maxSize = 129
    /// Resolution used when a 1D LUT is baked into a 3D table.
    static let bakedSize = 65

    public static func identity(size: Int) -> CubeLUT {
        var data = [Float](repeating: 0, count: size * size * size * 3)
        let scale = 1 / Float(size - 1)
        var i = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    data[i] = Float(r) * scale
                    data[i + 1] = Float(g) * scale
                    data[i + 2] = Float(b) * scale
                    i += 3
                }
            }
        }
        return CubeLUT(title: "Identity", size: size, data: data)
    }

    /// Builds a LUT by evaluating `f` at every lattice point.
    public static func generate(size: Int, title: String = "", _ f: (Vec3) -> Vec3) -> CubeLUT {
        var lut = identity(size: size)
        lut.title = title
        var i = 0
        while i < lut.data.count {
            let o = f(Vec3(lut.data[i], lut.data[i + 1], lut.data[i + 2]))
            lut.data[i] = o.x
            lut.data[i + 1] = o.y
            lut.data[i + 2] = o.z
            i += 3
        }
        return lut
    }

    @inline(__always)
    func entry(_ r: Int, _ g: Int, _ b: Int) -> Vec3 {
        let i = ((b * size + g) * size + r) * 3
        return Vec3(data[i], data[i + 1], data[i + 2])
    }

    /// Scale that maps an input colour into lattice-normalised 0…1.
    public var domainInvRange: Vec3 {
        let d = domainMax - domainMin
        return Vec3(d.x != 0 ? 1 / d.x : 1, d.y != 0 ? 1 / d.y : 1, d.z != 0 ? 1 / d.z : 1)
    }

    /// Tetrahedral interpolation — the same routine the shader uses.
    public func sample(_ color: Vec3) -> Vec3 {
        let n = Float(size - 1)
        let p = saturate3((color - domainMin) * domainInvRange) * n
        let fx = min(p.x.rounded(.down), n - 1), fy = min(p.y.rounded(.down), n - 1), fz = min(p.z.rounded(.down), n - 1)
        let r = Int(fx), g = Int(fy), b = Int(fz)
        let f = Vec3(p.x - fx, p.y - fy, p.z - fz)
        let c000 = entry(r, g, b)
        let c111 = entry(r + 1, g + 1, b + 1)
        if f.x > f.y {
            if f.y > f.z {
                let c100 = entry(r + 1, g, b), c110 = entry(r + 1, g + 1, b)
                return c000 + (c100 - c000) * f.x + (c110 - c100) * f.y + (c111 - c110) * f.z
            } else if f.x > f.z {
                let c100 = entry(r + 1, g, b), c101 = entry(r + 1, g, b + 1)
                return c000 + (c100 - c000) * f.x + (c101 - c100) * f.z + (c111 - c101) * f.y
            } else {
                let c001 = entry(r, g, b + 1), c101 = entry(r + 1, g, b + 1)
                return c000 + (c001 - c000) * f.z + (c101 - c001) * f.x + (c111 - c101) * f.y
            }
        } else {
            if f.z > f.y {
                let c001 = entry(r, g, b + 1), c011 = entry(r, g + 1, b + 1)
                return c000 + (c001 - c000) * f.z + (c011 - c001) * f.y + (c111 - c011) * f.x
            } else if f.z > f.x {
                let c010 = entry(r, g + 1, b), c011 = entry(r, g + 1, b + 1)
                return c000 + (c010 - c000) * f.y + (c011 - c010) * f.z + (c111 - c011) * f.x
            } else {
                let c010 = entry(r, g + 1, b), c110 = entry(r + 1, g + 1, b)
                return c000 + (c010 - c000) * f.y + (c110 - c010) * f.x + (c111 - c110) * f.z
            }
        }
    }

    // MARK: - Parsing

    public static func parse(_ data: Data, fallbackTitle: String = "") throws -> CubeLUT {
        if data.isEmpty { throw CubeLUTError.empty }
        // NUL-terminated copy so strtof can scan it in place.
        var bytes = [UInt8](data)
        bytes.append(0)

        var title = fallbackTitle
        var size3D = 0
        var size1D = 0
        var domainMin = Vec3(repeating: 0)
        var domainMax = Vec3(repeating: 1)
        var values: [Float] = []
        var lineNumber = 0

        try bytes.withUnsafeBufferPointer { buf in
            let base = UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: CChar.self)
            let count = buf.count - 1
            var pos = 0

            func parseFloats(from start: Int, max: Int) -> [Float] {
                var out: [Float] = []
                var cursor = base + start
                for _ in 0..<max {
                    var end: UnsafeMutablePointer<CChar>?
                    let v = strtof(cursor, &end)
                    guard let e = end, e != UnsafeMutablePointer(mutating: cursor) else { break }
                    out.append(v)
                    cursor = UnsafePointer(e)
                }
                return out
            }

            while pos < count {
                // Find the end of this line.
                var end = pos
                while end < count && buf[end] != 0x0A && buf[end] != 0x0D { end += 1 }
                lineNumber += 1
                var start = pos
                while start < end && (buf[start] == 0x20 || buf[start] == 0x09) { start += 1 }
                // Skip a UTF-8 byte-order mark on the first line.
                if lineNumber == 1 && end - start >= 3 && buf[start] == 0xEF && buf[start + 1] == 0xBB && buf[start + 2] == 0xBF {
                    start += 3
                }
                pos = end + 1
                if start >= end { continue }
                let c = buf[start]
                if c == 0x23 { continue } // '#'

                let isNumberStart = (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2E || c == 0x2B
                if isNumberStart {
                    // strtof stops at the line break because line breaks are whitespace it
                    // would skip — so limit it to three values per line.
                    let v = parseFloats(from: start, max: 3)
                    guard v.count == 3 else { throw CubeLUTError.malformed(line: lineNumber) }
                    values.append(contentsOf: v)
                    continue
                }

                // Keyword line.
                let line = String(decoding: UnsafeBufferPointer(rebasing: buf[start..<end]), as: UTF8.self)
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard let keyword = parts.first else { continue }
                switch keyword.uppercased() {
                case "TITLE":
                    let rest = line.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)
                    let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    if !trimmed.isEmpty { title = trimmed }
                case "LUT_3D_SIZE":
                    guard parts.count >= 2, let n = Int(parts[1]) else { throw CubeLUTError.malformed(line: lineNumber) }
                    size3D = n
                case "LUT_1D_SIZE":
                    guard parts.count >= 2, let n = Int(parts[1]) else { throw CubeLUTError.malformed(line: lineNumber) }
                    size1D = n
                case "DOMAIN_MIN":
                    let v = parts.dropFirst().compactMap { Float($0) }
                    guard v.count == 3 else { throw CubeLUTError.malformed(line: lineNumber) }
                    domainMin = Vec3(v[0], v[1], v[2])
                case "DOMAIN_MAX":
                    let v = parts.dropFirst().compactMap { Float($0) }
                    guard v.count == 3 else { throw CubeLUTError.malformed(line: lineNumber) }
                    domainMax = Vec3(v[0], v[1], v[2])
                case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                    let v = parts.dropFirst().compactMap { Float($0) }
                    guard v.count == 2 else { throw CubeLUTError.malformed(line: lineNumber) }
                    domainMin = Vec3(repeating: v[0])
                    domainMax = Vec3(repeating: v[1])
                default:
                    continue // Unknown keyword: ignore, as other readers do.
                }
            }
        }

        if size3D > 0 && size1D > 0 { throw CubeLUTError.shaperNotSupported }
        if size3D > 0 {
            guard size3D >= 2 && size3D <= maxSize else { throw CubeLUTError.unsupportedSize(size3D) }
            let expected = size3D * size3D * size3D
            guard values.count == expected * 3 else {
                throw CubeLUTError.wrongEntryCount(expected: expected, found: values.count / 3)
            }
            return CubeLUT(title: title, size: size3D, domainMin: domainMin, domainMax: domainMax, data: values)
        }
        if size1D > 0 {
            guard size1D >= 2 && size1D <= 65536 else { throw CubeLUTError.unsupportedSize(size1D) }
            guard values.count == size1D * 3 else {
                throw CubeLUTError.wrongEntryCount(expected: size1D, found: values.count / 3)
            }
            return bake1D(title: title, size1D: size1D, domainMin: domainMin, domainMax: domainMax, values: values)
        }
        throw CubeLUTError.missingSize
    }

    static func bake1D(title: String, size1D: Int, domainMin: Vec3, domainMax: Vec3, values: [Float]) -> CubeLUT {
        func curve(_ t: Float, channel: Int) -> Float {
            let p = saturatef(t) * Float(size1D - 1)
            let i = min(Int(p), size1D - 2)
            let f = p - Float(i)
            return mixf(values[i * 3 + channel], values[(i + 1) * 3 + channel], f)
        }
        var lut = generate(size: bakedSize, title: title) { c in
            Vec3(curve(c.x, channel: 0), curve(c.y, channel: 1), curve(c.z, channel: 2))
        }
        lut.domainMin = domainMin
        lut.domainMax = domainMax
        return lut
    }

    // MARK: - Writing

    public func cubeFileText() -> String {
        var out = ""
        out.reserveCapacity(data.count * 10)
        if !title.isEmpty { out += "TITLE \"\(title)\"\n" }
        out += "LUT_3D_SIZE \(size)\n"
        if domainMin != Vec3(repeating: 0) || domainMax != Vec3(repeating: 1) {
            out += "DOMAIN_MIN \(domainMin.x) \(domainMin.y) \(domainMin.z)\n"
            out += "DOMAIN_MAX \(domainMax.x) \(domainMax.y) \(domainMax.z)\n"
        }
        var i = 0
        while i < data.count {
            out += String(format: "%.6f %.6f %.6f\n", data[i], data[i + 1], data[i + 2])
            i += 3
        }
        return out
    }
}
