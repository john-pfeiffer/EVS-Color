import AppKit
import AVFoundation
import EVSColorCore
import ImageIO
import UniformTypeIdentifiers

enum MediaKind: String, Codable {
    case video
    case photo
}

/// One file in the media strip.
struct MediaItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let kind: MediaKind
    /// Camera make and model, when the file says; input settings are remembered per camera.
    var camera: String?
    /// The field of view a GoPro clip was shot in, when the file says.
    var recordedLens: GoProLens?
    var thumbnail: NSImage?

    var name: String { url.lastPathComponent }

    /// How the lens is straightened until told otherwise.
    var defaultLens: LensSettings { LensSettings(mode: recordedLens?.correction ?? .off) }
}

/// Looks at files without opening them in the viewer.
enum MediaProbe {
    static func isLUT(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "cube"
    }

    static func kind(of url: URL) -> MediaKind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .photo }
        return nil
    }

    /// Files to open for a list of dropped or chosen URLs: folders are opened one level deep.
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                out += children
                    .filter { isLUT($0) || kind(of: $0) != nil }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                out.append(url)
            }
        }
        return out
    }

    static func camera(of url: URL, kind: MediaKind) async -> String? {
        var make: String?
        var model: String?
        switch kind {
        case .photo:
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                make = tiff[kCGImagePropertyTIFFMake] as? String
                model = tiff[kCGImagePropertyTIFFModel] as? String
            }
        case .video:
            let metadata = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
            let makeKeys: [AVMetadataIdentifier] = [.commonIdentifierMake, .quickTimeMetadataMake, .quickTimeUserDataMake]
            let modelKeys: [AVMetadataIdentifier] = [.commonIdentifierModel, .quickTimeMetadataModel, .quickTimeUserDataModel]
            for key in makeKeys where make == nil {
                if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: key).first {
                    make = try? await item.load(.stringValue)
                }
            }
            for key in modelKeys where model == nil {
                if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: key).first {
                    model = try? await item.load(.stringValue)
                }
            }
        }
        let cleanMake = make?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanModel.isEmpty {
            if cleanMake.isEmpty || cleanModel.lowercased().hasPrefix(cleanMake.lowercased()) { return cleanModel }
            return cleanMake + " " + cleanModel
        }
        if !cleanMake.isEmpty { return cleanMake }
        return cameraFromFileName(url.deletingPathExtension().lastPathComponent)
    }

    /// The field of view a GoPro clip was shot in. Photos are not looked at.
    static func recordedLens(of url: URL, kind: MediaKind) async -> GoProLens? {
        kind == .video ? GoProFile.lens(of: url) : nil
    }

    /// Cameras that write no make or model into their video files can still be told
    /// apart by how they name them.
    static func cameraFromFileName(_ name: String) -> String? {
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

    static func thumbnail(of url: URL, kind: MediaKind) async -> NSImage? {
        let image: CGImage?
        switch kind {
        case .photo:
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 320,
            ]
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            } else {
                image = nil
            }
        case .video:
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            image = try? await generator.image(at: .zero).image
        }
        guard let image else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
