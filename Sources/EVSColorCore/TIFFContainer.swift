import Foundation

/// The bytes of a file, read with every access checked: a camera file comes from outside
/// the app, and a damaged one must fail to open, not crash.
struct ByteSource {
    let bytes: [UInt8]

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    var count: Int { bytes.count }

    func u8(_ offset: Int) -> Int? {
        offset >= 0 && offset < bytes.count ? Int(bytes[offset]) : nil
    }

    func u16(_ offset: Int, bigEndian: Bool) -> Int? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let a = Int(bytes[offset]), b = Int(bytes[offset + 1])
        return bigEndian ? a << 8 | b : b << 8 | a
    }

    func u32(_ offset: Int, bigEndian: Bool) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        let a = Int(bytes[offset]), b = Int(bytes[offset + 1]), c = Int(bytes[offset + 2]), d = Int(bytes[offset + 3])
        return bigEndian ? a << 24 | b << 16 | c << 8 | d : d << 24 | c << 16 | b << 8 | a
    }

    func slice(_ offset: Int, _ length: Int) -> ArraySlice<UInt8>? {
        guard offset >= 0, length >= 0, offset + length <= bytes.count else { return nil }
        return bytes[offset..<(offset + length)]
    }
}

/// One directory of a TIFF file. Camera raw files are TIFF files with more directories
/// hanging off the first, and the maker's own notes are a TIFF file inside the file.
struct TIFFDirectory {
    struct Entry {
        var type: Int
        var count: Int
        /// Where the value is, from the start of the file.
        var offset: Int
    }

    let source: ByteSource
    let bigEndian: Bool
    /// What offsets inside this directory count from.
    let base: Int
    private(set) var entries: [Int: Entry] = [:]
    /// The directory that follows this one, or 0.
    private(set) var next = 0

    private static let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8]

    init?(_ source: ByteSource, at offset: Int, base: Int = 0, bigEndian: Bool) {
        self.source = source
        self.bigEndian = bigEndian
        self.base = base
        let start = base + offset
        guard let count = source.u16(start, bigEndian: bigEndian), count <= 1000 else { return nil }
        for i in 0..<count {
            let e = start + 2 + i * 12
            guard let tag = source.u16(e, bigEndian: bigEndian), let type = source.u16(e + 2, bigEndian: bigEndian),
                  let n = source.u32(e + 4, bigEndian: bigEndian), let pointer = source.u32(e + 8, bigEndian: bigEndian) else { return nil }
            let size = (TIFFDirectory.sizes[type] ?? 1) * n
            entries[tag] = Entry(type: type, count: n, offset: size <= 4 ? e + 8 : base + pointer)
        }
        next = source.u32(start + 2 + count * 12, bigEndian: bigEndian) ?? 0
    }

    /// The first directory of a TIFF file that starts at `base`.
    static func first(in source: ByteSource, base: Int = 0) -> TIFFDirectory? {
        guard let a = source.u8(base), let b = source.u8(base + 1), a == b, a == 0x4D || a == 0x49 else { return nil }
        let big = a == 0x4D
        guard source.u16(base + 2, bigEndian: big) == 42, let offset = source.u32(base + 4, bigEndian: big) else { return nil }
        return TIFFDirectory(source, at: offset, base: base, bigEndian: big)
    }

    func directory(at offset: Int) -> TIFFDirectory? {
        TIFFDirectory(source, at: offset, base: base, bigEndian: bigEndian)
    }

    /// Whole numbers, whatever width they were stored in.
    func ints(_ tag: Int) -> [Int]? {
        guard let e = entries[tag], e.count <= 1 << 20 else { return nil }
        var out: [Int] = []
        out.reserveCapacity(e.count)
        for i in 0..<e.count {
            let value: Int?
            switch e.type {
            case 1, 6, 7: value = source.u8(e.offset + i)
            case 3, 8: value = source.u16(e.offset + i * 2, bigEndian: bigEndian)
            case 4, 9: value = source.u32(e.offset + i * 4, bigEndian: bigEndian)
            default: value = nil
            }
            guard let value else { return nil }
            out.append(value)
        }
        return out
    }

    func int(_ tag: Int) -> Int? {
        ints(tag)?.first
    }

    func rationals(_ tag: Int) -> [Double]? {
        guard let e = entries[tag], e.type == 5 || e.type == 10, e.count <= 4096 else { return nil }
        var out: [Double] = []
        for i in 0..<e.count {
            guard let n = source.u32(e.offset + i * 8, bigEndian: bigEndian),
                  let d = source.u32(e.offset + i * 8 + 4, bigEndian: bigEndian) else { return nil }
            out.append(d == 0 ? 0 : Double(n) / Double(d))
        }
        return out
    }

    func bytes(_ tag: Int) -> ArraySlice<UInt8>? {
        guard let e = entries[tag] else { return nil }
        return source.slice(e.offset, e.count * (TIFFDirectory.sizes[e.type] ?? 1))
    }

    /// Text, up to its first zero byte, without the spaces cameras pad it with.
    func string(_ tag: Int) -> String? {
        guard let raw = bytes(tag) else { return nil }
        return TIFFDirectory.text(raw)
    }

    static func text(_ raw: ArraySlice<UInt8>) -> String {
        let end = raw.firstIndex(of: 0) ?? raw.endIndex
        return String(decoding: raw[raw.startIndex..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Where a value is in the file and how many bytes it takes.
    func range(_ tag: Int) -> (offset: Int, length: Int)? {
        guard let e = entries[tag] else { return nil }
        return (e.offset, e.count * (TIFFDirectory.sizes[e.type] ?? 1))
    }
}

/// Writes the few TIFF structures a test file or a sample needs.
struct TIFFWriter {
    enum Value {
        case shorts([Int])
        case longs([Int])
        case text(String)
        case bytes([UInt8])
        /// Numerator and denominator pairs.
        case rationals([(Int, Int)])
    }

    /// One directory as big-endian bytes, to sit at `offset` from the base its offsets
    /// count from. Values that do not fit in the entry follow the directory.
    static func directory(_ fields: [(tag: Int, value: Value)], at offset: Int, next: Int = 0) -> [UInt8] {
        let sorted = fields.sorted { $0.tag < $1.tag }
        var head: [UInt8] = be16(sorted.count)
        var tail: [UInt8] = []
        let tailStart = offset + 2 + sorted.count * 12 + 4
        for field in sorted {
            let type: Int, count: Int
            var data: [UInt8]
            switch field.value {
            case .shorts(let v): type = 3; count = v.count; data = v.flatMap(be16)
            case .longs(let v): type = 4; count = v.count; data = v.flatMap(be32)
            case .text(let s): data = Array(s.utf8) + [0]; type = 2; count = data.count
            case .bytes(let b): type = 7; count = b.count; data = b
            case .rationals(let r): type = 5; count = r.count; data = r.flatMap { be32($0.0) + be32($0.1) }
            }
            head += be16(field.tag) + be16(type) + be32(count)
            if data.count <= 4 {
                head += data + [UInt8](repeating: 0, count: 4 - data.count)
            } else {
                head += be32(tailStart + tail.count)
                tail += data
                if tail.count % 2 == 1 { tail.append(0) }
            }
        }
        return head + be32(next) + tail
    }

    static func be16(_ v: Int) -> [UInt8] {
        [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    static func be32(_ v: Int) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }
}
