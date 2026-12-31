import CEVSWin
import EVSColorCore
import Foundation

public enum RendererError: Error, LocalizedError, CustomStringConvertible {
    public var description: String { errorDescription ?? "the graphics failed" }

    case noDevice(String)
    case shaderCompilation(String)
    case resource(String)

    public var errorDescription: String? {
        switch self {
        case .noDevice(let m): return "This PC's graphics could not be used: \(m)"
        case .shaderCompilation(let m): return "The shaders failed to compile: \(m)"
        case .resource(let m): return "Could not create a graphics resource: \(m)"
        }
    }
}

/// What a texture holds in each pixel.
public enum GPUFormat {
    case rgba8, bgra8, rgba16, rgba16Float, rgba32Float, r16, rg16, rg32Float, rgb10a2

    var native: EVSFormat {
        switch self {
        case .rgba8: return EVSFormatRGBA8
        case .bgra8: return EVSFormatBGRA8
        case .rgba16: return EVSFormatRGBA16
        case .rgba16Float: return EVSFormatRGBA16Float
        case .rgba32Float: return EVSFormatRGBA32Float
        case .r16: return EVSFormatR16
        case .rg16: return EVSFormatRG16
        case .rg32Float: return EVSFormatRG32Float
        case .rgb10a2: return EVSFormatRGB10A2
        }
    }

    public var bytesPerPixel: Int {
        switch self {
        case .rgba8, .bgra8, .rg16, .rgb10a2: return 4
        case .rgba16, .rgba16Float, .rg32Float: return 8
        case .rgba32Float: return 16
        case .r16: return 2
        }
    }
}

func text(_ characters: [CChar]) -> String {
    characters.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}

/// Direct3D on one graphics adapter: the hardware of the PC, or Windows' own software
/// renderer where there is none (and in tests, which have to give the same result on
/// every machine).
public final class GPUDevice {
    /// The device as the part that talks to Windows knows it.
    public let pointer: OpaquePointer
    public let name: String
    public let isSoftware: Bool
    /// The pixel shaders compiled so far, by the name of their pass.
    private var shaders: [String: OpaquePointer] = [:]

    public init(software: Bool = false) throws {
        var message = [CChar](repeating: 0, count: 4096)
        guard let made = evs_gpu_create(software ? 1 : 0, Shaders.hlslVertex, "evs_vertex", &message, Int32(message.count)) else {
            let reason = text(message)
            throw RendererError.noDevice(reason.isEmpty ? "Direct3D is part of Windows only." : reason)
        }
        pointer = made
        var adapter = [CChar](repeating: 0, count: 256)
        var soft: Int32 = 0
        evs_gpu_describe(made, &adapter, Int32(adapter.count), &soft)
        name = text(adapter)
        isSoftware = soft != 0
    }

    deinit {
        for shader in shaders.values {
            evs_shader_destroy(shader)
        }
        evs_gpu_destroy(pointer)
    }

    /// The pixel shader of a pass, compiled the first time it is asked for.
    func shader(_ fragment: String) throws -> OpaquePointer {
        if let made = shaders[fragment] { return made }
        guard let pass = Shaders.hlslPass(fragment) else {
            throw RendererError.shaderCompilation("missing function \(fragment)")
        }
        var message = [CChar](repeating: 0, count: 8192)
        guard let made = evs_shader_create(pointer, pass.source, pass.name, &message, Int32(message.count)) else {
            throw RendererError.shaderCompilation("\(fragment): \(text(message))")
        }
        shaders[fragment] = made
        return made
    }

    /// A picture, or with `depth` a volume. `levels` is how many sizes a picture has,
    /// each half the one before: 0 for all there are.
    public func makeTexture(width: Int, height: Int, depth: Int = 0, format: GPUFormat, levels: Int = 1,
                            renderTarget: Bool = false) -> GPUTexture? {
        guard let made = evs_texture_create(pointer, Int32(width), Int32(height), Int32(depth), format.native,
                                            Int32(levels), renderTarget ? 1 : 0) else { return nil }
        return GPUTexture(device: self, pointer: made, format: format)
    }
}

/// A texture on the graphics card, let go of with its last reference.
public final class GPUTexture {
    public let device: GPUDevice
    /// The texture as the part that talks to Windows knows it.
    public let pointer: OpaquePointer
    public let format: GPUFormat
    public let width: Int
    public let height: Int
    /// How many sizes the picture is held in.
    public let mipmapLevelCount: Int

    init(device: GPUDevice, pointer: OpaquePointer, format: GPUFormat) {
        self.device = device
        self.pointer = pointer
        self.format = format
        width = Int(evs_texture_width(pointer))
        height = Int(evs_texture_height(pointer))
        mipmapLevelCount = Int(evs_texture_levels(pointer))
    }

    deinit {
        evs_texture_destroy(pointer)
    }

    /// One texture for each level, so a pass can read one level while it draws the next.
    public func levelViews() -> [GPUTexture] {
        (0..<mipmapLevelCount).compactMap { level in
            evs_texture_level(device.pointer, pointer, Int32(level)).map { GPUTexture(device: device, pointer: $0, format: format) }
        }
    }

    /// Fills the picture, or the volume slice after slice, from rows of `rowBytes`.
    public func write(_ bytes: UnsafeRawBufferPointer, rowBytes: Int) {
        _ = evs_texture_write(device.pointer, pointer, bytes.baseAddress, Int32(rowBytes))
    }

    /// Works out the smaller levels of a picture that was written.
    public func makeLevels() {
        evs_texture_make_levels(device.pointer, pointer)
    }

    /// The picture's bytes, row after row from the top. Nil when it cannot be read back.
    public func bytes() -> [UInt8]? {
        let rowBytes = width * format.bytesPerPixel
        var out = [UInt8](repeating: 0, count: rowBytes * height)
        let done = out.withUnsafeMutableBytes { evs_texture_read(device.pointer, pointer, $0.baseAddress, Int32(rowBytes)) }
        return done != 0 ? out : nil
    }

    /// The pixels of an `rgba16Float` picture as half floats.
    public func halfPixels() -> [UInt16]? {
        guard format == .rgba16Float else { return nil }
        var out = [UInt16](repeating: 0, count: width * height * 4)
        let done = out.withUnsafeMutableBytes { evs_texture_read(device.pointer, pointer, $0.baseAddress, Int32(width * 8)) }
        return done != 0 ? out : nil
    }
}
