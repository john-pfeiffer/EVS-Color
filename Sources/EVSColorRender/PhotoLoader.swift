import CoreGraphics
import CoreImage
import EVSColorCore
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

public enum PhotoError: Error, LocalizedError {
    case unreadable(String)
    case tooLarge
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "“\(name)” could not be opened as an image."
        case .tooLarge: return "The image is too large for this Mac's graphics hardware."
        case .writeFailed(let name): return "“\(name)” could not be written."
        }
    }
}

public struct LoadedPhoto {
    public let texture: MTLTexture
    public let width: Int
    public let height: Int
    public let isRAW: Bool
    /// The app developed the raw file itself: the texture holds the light of the scene,
    /// for the "Nikon D300 RAW" profile, not yet a picture for a screen.
    public let isDeveloped: Bool

    public var source: FrameSource {
        FrameSource(pixels: .rgb(texture), storedWidth: width, storedHeight: height)
    }
}

/// Decodes still images (including camera RAW through Apple's decoder) into textures.
public final class PhotoLoader {
    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private let context: CIContext

    public init(device: MTLDevice) {
        self.device = device
        queue = device.makeCommandQueue()
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }

    public static func isRAW(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .rawImage) ?? false
    }

    static func bitDepth(of url: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let depth = props[kCGImagePropertyDepth] as? Int else { return 8 }
        return depth
    }

    /// A raw file the app develops itself, taken apart. Nil for every other file.
    public static func developable(_ url: URL) -> NikonFile? {
        guard NikonFile.hasRawExtension(url.lastPathComponent),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let file = try? NikonFile(data), file.canDevelop else { return nil }
        return file
    }

    /// A raw file developed by the app: linear light, upright, as half floats.
    private func developed(_ url: URL) -> LoadedPhoto? {
        guard let file = PhotoLoader.developable(url), let picture = try? file.develop(),
              picture.width <= 16384, picture.height <= 16384 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: picture.width, height: picture.height, mipmapped: true)
        d.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        picture.pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: picture.width * 8)
        }
        if let cb = queue?.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cb.commit()
        }
        return LoadedPhoto(texture: texture, width: picture.width, height: picture.height, isRAW: true, isDeveloped: true)
    }

    /// Loads the image upright (orientation applied) with sRGB-encoded values.
    ///
    /// With `develop`, a raw file the app knows how to develop is developed by the app
    /// instead: see `LoadedPhoto.isDeveloped`. Any other file loads as usual.
    public func load(url: URL, develop: Bool = false) throws -> LoadedPhoto {
        if develop, let photo = developed(url) {
            return photo
        }
        let raw = PhotoLoader.isRAW(url)
        var image: CIImage?
        if raw, let filter = CIRAWFilter(imageURL: url) {
            image = filter.outputImage
        }
        if image == nil {
            image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        }
        guard var img = image, !img.extent.isInfinite, img.extent.width >= 1, img.extent.height >= 1 else {
            throw PhotoError.unreadable(url.lastPathComponent)
        }
        let extent = img.extent.integral
        img = img.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let w = Int(extent.width), h = Int(extent.height)
        guard w <= 16384 && h <= 16384 else { throw PhotoError.tooLarge }

        // 8-bit files stay 8-bit on the GPU; anything deeper gets half-float.
        let deep = raw || PhotoLoader.bitDepth(of: url) > 8
        let pixelFormat: MTLPixelFormat = deep ? .rgba16Float : .rgba8Unorm
        let rowBytes = w * (deep ? 8 : 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw PhotoError.unreadable(url.lastPathComponent)
        }

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: w, height: h, mipmapped: true)
        d.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: d) else { throw PhotoError.tooLarge }

        let bytes = UnsafeMutableRawPointer.allocate(byteCount: rowBytes * h, alignment: 16)
        defer { bytes.deallocate() }
        context.render(img, toBitmap: bytes, rowBytes: rowBytes,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: deep ? .RGBAh : .RGBA8, colorSpace: colorSpace)
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: rowBytes)

        // Mip levels keep a large photo clean when it is shown small.
        if let cb = queue?.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cb.commit()
        }
        return LoadedPhoto(texture: texture, width: w, height: h, isRAW: raw, isDeveloped: false)
    }
}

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

    var type: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        case .png: return .png
        }
    }
}

public enum PhotoExporter {
    /// Writes a rendered frame (an `rgba16Float` texture from `Renderer.renderImage`).
    /// Camera metadata is carried over from `metadataFrom` when given.
    public static func write(texture: MTLTexture, to url: URL, format: PhotoFormat, quality: Double = 0.92,
                             metadataFrom sourceURL: URL? = nil) throws {
        let w = texture.width, h = texture.height
        let floats = Renderer.readPixels(texture)
        var pixels = [UInt16](repeating: 65535, count: w * h * 4)
        for i in 0..<(w * h) {
            pixels[i * 4] = UInt16(min(max(floats[i * 4], 0), 1) * 65535 + 0.5)
            pixels[i * 4 + 1] = UInt16(min(max(floats[i * 4 + 1], 0), 1) * 65535 + 0.5)
            pixels[i * 4 + 2] = UInt16(min(max(floats[i * 4 + 2], 0), 1) * 65535 + 0.5)
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8,
                                  space: colorSpace, bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw PhotoError.writeFailed(url.lastPathComponent)
        }

        var props: [CFString: Any] = [:]
        if let sourceURL = sourceURL,
           let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let existing = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            props = existing
            // The pixels are already upright and re-encoded: drop what no longer applies.
            props[kCGImagePropertyOrientation] = 1
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
            for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                        kCGImagePropertyColorModel, kCGImagePropertyProfileName] {
                props.removeValue(forKey: key)
            }
        }
        props[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw PhotoError.writeFailed(url.lastPathComponent)
        }
    }
}
