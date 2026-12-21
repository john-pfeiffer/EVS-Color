import CoreGraphics
import CoreVideo
import EVSColorCore
import Foundation
import Metal

/// Layout of the biplanar Y′CbCr pixel formats the app works with.
public struct PlanarFormat {
    public let bitDepth: Int
    public let containerBits: Int
    public let fullRange: Bool
    public let lumaFormat: MTLPixelFormat
    public let chromaFormat: MTLPixelFormat

    public init?(pixelFormat: OSType) {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            (bitDepth, containerBits, fullRange, lumaFormat, chromaFormat) = (10, 16, false, .r16Unorm, .rg16Unorm)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            (bitDepth, containerBits, fullRange, lumaFormat, chromaFormat) = (10, 16, true, .r16Unorm, .rg16Unorm)
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            (bitDepth, containerBits, fullRange, lumaFormat, chromaFormat) = (8, 8, false, .r8Unorm, .rg8Unorm)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            (bitDepth, containerBits, fullRange, lumaFormat, chromaFormat) = (8, 8, true, .r8Unorm, .rg8Unorm)
        default:
            return nil
        }
    }
}

public enum VideoGeometry {
    /// Clockwise quarter turns a track's preferred transform asks for.
    public static func quarterTurns(for t: CGAffineTransform) -> Int {
        let a = t.a.rounded(), b = t.b.rounded(), c = t.c.rounded(), d = t.d.rounded()
        if a == 0 && b == 1 && c == -1 && d == 0 { return 1 }
        if a == -1 && b == 0 && c == 0 && d == -1 { return 2 }
        if a == 0 && b == -1 && c == 1 && d == 0 { return 3 }
        return 0
    }
}

/// Wraps decoded video frames as Metal textures without copying them.
public final class PixelBufferTextureCache {
    private let cache: CVMetalTextureCache

    public init(device: MTLDevice) throws {
        var out: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &out) == kCVReturnSuccess,
              let c = out else {
            throw RendererError.resource("texture cache")
        }
        cache = c
    }

    /// The two plane textures of a pixel buffer. Keep this value alive until the GPU
    /// has finished with the textures.
    public final class Planes {
        public let luma: MTLTexture
        public let chroma: MTLTexture
        public let format: PlanarFormat
        let buffer: CVPixelBuffer
        let references: [CVMetalTexture]

        init(luma: MTLTexture, chroma: MTLTexture, format: PlanarFormat, buffer: CVPixelBuffer, references: [CVMetalTexture]) {
            self.luma = luma
            self.chroma = chroma
            self.format = format
            self.buffer = buffer
            self.references = references
        }
    }

    public func planes(for buffer: CVPixelBuffer, renderTarget: Bool = false) -> Planes? {
        guard let format = PlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(buffer)),
              CVPixelBufferGetPlaneCount(buffer) >= 2 else { return nil }
        var usage: MTLTextureUsage = [.shaderRead]
        if renderTarget { usage.insert(.renderTarget) }
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        var textures: [MTLTexture] = []
        var references: [CVMetalTexture] = []
        for (plane, pixelFormat) in [(0, format.lumaFormat), (1, format.chromaFormat)] {
            let w = CVPixelBufferGetWidthOfPlane(buffer, plane)
            let h = CVPixelBufferGetHeightOfPlane(buffer, plane)
            var out: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, buffer, attributes, pixelFormat, w, h, plane, &out)
            guard status == kCVReturnSuccess, let ref = out, let texture = CVMetalTextureGetTexture(ref) else {
                return nil
            }
            textures.append(texture)
            references.append(ref)
        }
        return Planes(luma: textures[0], chroma: textures[1], format: format, buffer: buffer, references: references)
    }

    public func flush() {
        CVMetalTextureCacheFlush(cache, 0)
    }

    // MARK: Colour tags

    static func attachment(_ buffer: CVPixelBuffer, _ key: CFString) -> String? {
        CVBufferCopyAttachment(buffer, key, nil) as? String
    }

    public static func matrix(of buffer: CVPixelBuffer) -> YCbCr.Matrix {
        if let v = attachment(buffer, kCVImageBufferYCbCrMatrixKey) {
            if v == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { return .bt2020 }
            if v == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) { return .bt601 }
            if v == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) { return .bt709 }
        }
        // Untagged: follow the usual convention of BT.601 for standard definition.
        return CVPixelBufferGetHeight(buffer) < 720 ? .bt601 : .bt709
    }

    public static func primaries(of buffer: CVPixelBuffer) -> Primaries {
        if let v = attachment(buffer, kCVImageBufferColorPrimariesKey),
           v == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
            return .rec2020
        }
        return .rec709
    }

    /// Offset (in uv) to add when sampling chroma so it lines up with luma.
    static func chromaOffset(of buffer: CVPixelBuffer) -> SIMD2<Float> {
        let w = Float(max(CVPixelBufferGetWidth(buffer), 1))
        if let v = attachment(buffer, kCVImageBufferChromaLocationTopFieldKey),
           v == (kCVImageBufferChromaLocation_Center as String) {
            return SIMD2<Float>(0, 0)
        }
        // Left-sited chroma (the H.264 / HEVC default) sits half a luma pixel to the left.
        return SIMD2<Float>(0.5 / w, 0)
    }

    /// A decoded video frame as a renderer source. Also returns the object that must be
    /// kept alive until the command buffer using the source has completed.
    public func makeSource(from buffer: CVPixelBuffer, quarterTurns: Int) -> (source: FrameSource, keepAlive: Planes)? {
        guard let p = planes(for: buffer) else { return nil }
        let rows = YCbCr.toRGBRows(
            matrix: PixelBufferTextureCache.matrix(of: buffer), bitDepth: p.format.bitDepth,
            containerBits: p.format.containerBits, fullRange: p.format.fullRange)
        let source = FrameSource(
            pixels: .yuv(luma: p.luma, chroma: p.chroma, rows: rows,
                         chromaOffset: PixelBufferTextureCache.chromaOffset(of: buffer)),
            storedWidth: CVPixelBufferGetWidth(buffer), storedHeight: CVPixelBufferGetHeight(buffer),
            quarterTurns: quarterTurns, primaries: PixelBufferTextureCache.primaries(of: buffer))
        return (source, p)
    }

    /// Creates an IOSurface-backed pixel buffer the GPU can read and write.
    public static func makePixelBuffer(width: Int, height: Int, pixelFormat: OSType) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var out: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat, attrs as CFDictionary, &out) == kCVReturnSuccess else {
            return nil
        }
        return out
    }

    /// Marks a buffer as Rec.709 video so encoders and players interpret it correctly.
    public static func tagRec709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }
}
