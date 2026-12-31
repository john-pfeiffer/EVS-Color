import Foundation

/// The kinds of file a finished photo is written as.
public enum PhotoFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg, heic, tiff, png

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF (16-bit)"
        case .png: return "PNG"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tif"
        case .png: return "png"
        }
    }

    /// The formats this system can write: HEIC only where the system has an encoder
    /// for it, which is on the Mac.
    public static var writable: [PhotoFormat] {
        #if canImport(ImageIO)
        return allCases
        #else
        return allCases.filter { $0 != .heic }
        #endif
    }
}
