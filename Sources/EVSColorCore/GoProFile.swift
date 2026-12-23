import Foundation

/// The field of view a GoPro clip was recorded in, as the camera notes it in the file.
public enum GoProLens: Equatable, CaseIterable {
    case wide
    case superView
    case hyperView
    /// Straightened in the camera already.
    case linear

    public var displayName: String {
        switch self {
        case .wide: return "Wide"
        case .superView: return "SuperView"
        case .hyperView: return "HyperView"
        case .linear: return "Linear"
        }
    }

    /// The correction that makes the picture look normal.
    public var correction: LensMode {
        switch self {
        case .wide: return .wide
        case .superView: return .superView
        case .hyperView: return .hyperView
        case .linear: return .off
        }
    }

    /// The letter GoPro uses for it.
    init?(code: UInt8) {
        switch code {
        case UInt8(ascii: "W"): self = .wide
        case UInt8(ascii: "S"): self = .superView
        case UInt8(ascii: "H"): self = .hyperView
        case UInt8(ascii: "L"): self = .linear
        default: return nil
        }
    }
}

/// Reads what a GoPro notes about itself in the header of an MP4 file.
///
/// The notes are in the box `moov/udta/GPMF`, in GoPro's own format
/// (https://github.com/gopro/gpmf-parser). Only box headers and that one box are read, so
/// this is quick however long the clip is.
public enum GoProFile {
    /// The field of view, or nil if the file does not say or names one that this app does
    /// not know.
    public static func lens(of url: URL) -> GoProLens? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return nil }
        var range: Range<UInt64> = 0..<end
        for type in ["moov", "udta", "GPMF"] {
            guard let inner = box(type, in: range, of: file) else { return nil }
            range = inner
        }
        // A few kilobytes in practice.
        guard range.count <= 4 << 20, let notes = read(range.count, at: range.lowerBound, of: file) else { return nil }
        return lens(inNotes: notes)
    }

    private static func read(_ count: Int, at offset: UInt64, of file: FileHandle) -> [UInt8]? {
        guard count > 0, (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.read(upToCount: count), data.count == count else { return nil }
        return [UInt8](data)
    }

    private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The contents of the first box of a type among those that fill `range`.
    private static func box(_ type: String, in range: Range<UInt64>, of file: FileHandle) -> Range<UInt64>? {
        let wanted = Array(type.utf8)
        var offset = range.lowerBound
        // A camera writes a handful of boxes at each level; a damaged file could go on.
        for _ in 0..<1000 {
            guard range.upperBound - offset >= 8, let head = read(8, at: offset, of: file) else { return nil }
            var size = bigEndian(head[0..<4])
            var start = offset + 8
            if size == 1 {
                // Too large for 32 bits: the real size follows.
                guard range.upperBound - offset >= 16, let long = read(8, at: start, of: file) else { return nil }
                size = bigEndian(long[...])
                start += 8
            } else if size == 0 {
                // The last box, reaching to the end.
                size = range.upperBound - offset
            }
            guard size >= start - offset, size <= range.upperBound - offset else { return nil }
            if Array(head[4..<8]) == wanted {
                return start..<(offset + size)
            }
            offset += size
        }
        return nil
    }

    /// Looks for the field of view in GoPro's notes: entries of a four-letter key, a type,
    /// a sample size and a count, then the samples, padded to four bytes. An entry of type
    /// 0 holds further entries.
    static func lens(inNotes notes: [UInt8]) -> GoProLens? {
        lens(in: notes[...], depth: 0)
    }

    private static func lens(in notes: ArraySlice<UInt8>, depth: Int) -> GoProLens? {
        let key = Array("VFOV".utf8)
        var offset = notes.startIndex
        while notes.endIndex - offset >= 8 {
            let type = notes[offset + 4]
            let length = Int(notes[offset + 5]) * Int(bigEndian(notes[(offset + 6)..<(offset + 8)]))
            let start = offset + 8
            guard length <= notes.endIndex - start else { return nil }
            if type == 0 {
                if depth < 8, let found = lens(in: notes[start..<(start + length)], depth: depth + 1) {
                    return found
                }
            } else if notes[offset..<(offset + 4)].elementsEqual(key), type == UInt8(ascii: "c"), length > 0 {
                return GoProLens(code: notes[start])
            }
            offset = min(start + (length + 3) / 4 * 4, notes.endIndex)
        }
        return nil
    }
}
