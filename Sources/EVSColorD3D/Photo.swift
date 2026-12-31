import CEVSWin
import EVSColorCore
import Foundation

public enum PhotoError: Error, LocalizedError {
    case unreadable(String, String)
    case tooLarge
    case writeFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name, let why): return "“\(name)” could not be opened as an image\(why.isEmpty ? "." : ": \(why).")"
        case .tooLarge: return "The image is too large for this PC's graphics hardware."
        case .writeFailed(let name, let why): return "“\(name)” could not be written\(why.isEmpty ? "." : ": \(why).")"
        }
    }
}

public struct LoadedPhoto {
    public let texture: GPUTexture
    public let width: Int
    public let height: Int
    public let isRAW: Bool
    /// The app developed the raw file itself: the texture holds the light of the scene,
    /// for the "Nikon D300 RAW" profile, not yet a picture for a screen.
    public let isDeveloped: Bool
    /// Who made the camera and which one it is, as the file says. Empty when it does not.
    public let make: String
    public let model: String

    public var source: FrameSource {
        FrameSource(pixels: .rgb(texture), storedWidth: width, storedHeight: height)
    }
}

/// A file's path the way Windows takes it: UTF-16 with a zero at the end.
func widePath(_ url: URL) -> [UInt16] {
    let path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    return Array(path.utf16) + [0]
}

/// Decodes still images into textures: JPEG, PNG, TIFF and what else Windows can read,
/// and Nikon D300 raw files through the app's own developer.
///
/// A file's colours are taken as sRGB. An embedded colour profile is not applied yet.
public final class PhotoLoader {
    /// The longest side Direct3D 11 takes.
    static let longestSide = 16384

    private let device: GPUDevice

    public init(device: GPUDevice) {
        self.device = device
    }

    /// A raw file the app develops itself, taken apart. Nil for every other file.
    public static func developable(_ url: URL) -> NikonFile? {
        guard NikonFile.hasRawExtension(url.lastPathComponent),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let file = try? NikonFile(data), file.canDevelop else { return nil }
        return file
    }

    /// A raw file developed by the app: linear light, upright, as half floats.
    public func developed(_ file: NikonFile) -> LoadedPhoto? {
        guard let picture = try? file.develop() else { return nil }
        return photo(from: picture, model: file.model)
    }

    /// A developed raw file as a texture. Developing takes a while and needs no graphics
    /// card, so an app does that on another thread and comes here with the result.
    public func photo(from picture: DevelopedPicture, model: String) -> LoadedPhoto? {
        guard picture.width <= PhotoLoader.longestSide, picture.height <= PhotoLoader.longestSide,
              let texture = device.makeTexture(width: picture.width, height: picture.height, format: .rgba16Float, levels: 0) else {
            return nil
        }
        picture.pixels.withUnsafeBytes { texture.write($0, rowBytes: picture.width * 8) }
        texture.makeLevels()
        return LoadedPhoto(texture: texture, width: picture.width, height: picture.height, isRAW: true, isDeveloped: true,
                           make: "NIKON CORPORATION", model: model)
    }

    /// A small copy of a picture for a list of files, as BGRA bytes a window can draw,
    /// and the camera the file names. Nil for a file Windows cannot read.
    public func small(url: URL, maxSide: Int) -> (texture: GPUTexture, make: String, model: String)? {
        var image = EVSImage()
        var message = [CChar](repeating: 0, count: 512)
        guard evs_image_load_small(widePath(url), Int32(maxSide), &image, &message, Int32(message.count)) != 0,
              let pixels = image.pixels else { return nil }
        defer { evs_image_free(&image) }
        let w = Int(image.width), h = Int(image.height)
        // Sixteen bits or eight, red first: to eight bits, blue first.
        let deep = image.bits > 8
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        let bytes = UnsafeRawBufferPointer(start: pixels, count: w * h * (deep ? 8 : 4))
        for i in 0..<(w * h) {
            if deep {
                bgra[i * 4] = bytes[i * 8 + 5]
                bgra[i * 4 + 1] = bytes[i * 8 + 3]
                bgra[i * 4 + 2] = bytes[i * 8 + 1]
            } else {
                bgra[i * 4] = bytes[i * 4 + 2]
                bgra[i * 4 + 1] = bytes[i * 4 + 1]
                bgra[i * 4 + 2] = bytes[i * 4]
            }
        }
        guard let texture = device.makeTexture(width: w, height: h, format: .bgra8) else { return nil }
        bgra.withUnsafeBytes { texture.write($0, rowBytes: w * 4) }
        let make = withUnsafeBytes(of: image.make) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let model = withUnsafeBytes(of: image.model) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (texture, make, model)
    }

    /// A raw file's own small picture as a texture a window can draw.
    public func small(_ thumbnail: RawThumbnail) -> GPUTexture? {
        var bgra = thumbnail.pixels
        for i in 0..<(thumbnail.width * thumbnail.height) {
            bgra.swapAt(i * 4, i * 4 + 2)
        }
        guard let texture = device.makeTexture(width: thumbnail.width, height: thumbnail.height, format: .bgra8) else { return nil }
        bgra.withUnsafeBytes { texture.write($0, rowBytes: thumbnail.width * 4) }
        return texture
    }

    /// Loads the image upright (orientation applied) with sRGB-encoded values.
    ///
    /// With `develop`, a raw file the app knows how to develop is developed by the app
    /// instead: see `LoadedPhoto.isDeveloped`. Any other file loads as usual.
    public func load(url: URL, develop: Bool = false) throws -> LoadedPhoto {
        if develop, let file = PhotoLoader.developable(url), let photo = developed(file) {
            return photo
        }
        var image = EVSImage()
        var message = [CChar](repeating: 0, count: 512)
        let path = widePath(url)
        guard evs_image_load(path, &image, &message, Int32(message.count)) != 0, let pixels = image.pixels else {
            throw PhotoError.unreadable(url.lastPathComponent, text(message))
        }
        defer { evs_image_free(&image) }
        let w = Int(image.width), h = Int(image.height)
        guard w <= PhotoLoader.longestSide, h <= PhotoLoader.longestSide else { throw PhotoError.tooLarge }

        // 8-bit files stay 8-bit on the GPU; anything deeper keeps its 16 bits.
        let deep = image.bits > 8
        let rowBytes = w * (deep ? 8 : 4)
        // Smaller levels keep a large photo clean when it is shown small.
        guard let texture = device.makeTexture(width: w, height: h, format: deep ? .rgba16 : .rgba8, levels: 0) else {
            throw PhotoError.tooLarge
        }
        texture.write(UnsafeRawBufferPointer(start: pixels, count: rowBytes * h), rowBytes: rowBytes)
        texture.makeLevels()
        let make = withUnsafeBytes(of: image.make) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let model = withUnsafeBytes(of: image.model) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return LoadedPhoto(texture: texture, width: w, height: h, isRAW: NikonFile.hasRawExtension(url.lastPathComponent),
                           isDeveloped: false, make: make, model: model)
    }
}

public enum PhotoExporter {
    /// Writes a rendered frame (an `rgba16Float` texture from `Renderer.renderImage`):
    /// JPEG in 8 bits, PNG and TIFF in 16. The camera's own notes are not carried over yet.
    public static func write(texture: GPUTexture, to url: URL, format: PhotoFormat, quality: Double = 0.92) throws {
        let type: EVSFileType
        switch format {
        case .jpeg: type = EVSFileJPEG
        case .png: type = EVSFilePNG
        case .tiff: type = EVSFileTIFF
        case .heic: throw PhotoError.writeFailed(url.lastPathComponent, "HEIC is written on the Mac only")
        }
        let w = texture.width, h = texture.height
        let floats = Renderer.readPixels(texture)
        guard floats.count == w * h * 4 else { throw PhotoError.writeFailed(url.lastPathComponent, "the picture could not be read back") }
        var pixels = [UInt16](repeating: 65535, count: w * h * 4)
        for i in 0..<(w * h) {
            pixels[i * 4] = UInt16(min(max(floats[i * 4], 0), 1) * 65535 + 0.5)
            pixels[i * 4 + 1] = UInt16(min(max(floats[i * 4 + 1], 0), 1) * 65535 + 0.5)
            pixels[i * 4 + 2] = UInt16(min(max(floats[i * 4 + 2], 0), 1) * 65535 + 0.5)
        }
        var message = [CChar](repeating: 0, count: 512)
        let path = widePath(url)
        guard evs_image_save(path, type, Int32(w), Int32(h), pixels, Float(quality), &message, Int32(message.count)) != 0 else {
            throw PhotoError.writeFailed(url.lastPathComponent, text(message))
        }
    }
}
