import CoreVideo
import EVSColorCore
import Foundation
import Metal

public enum RendererError: Error, LocalizedError {
    case noDevice
    case shaderCompilation(String)
    case resource(String)

    public var errorDescription: String? {
        switch self {
        case .noDevice: return "This Mac has no Metal graphics device."
        case .shaderCompilation(let m): return "The shaders failed to compile: \(m)"
        case .resource(let m): return "Could not create a graphics resource: \(m)"
        }
    }
}

/// One frame of source picture, ready for the GPU.
public struct FrameSource {
    public enum Pixels {
        /// R′G′B′ in a single texture (photos).
        case rgb(MTLTexture)
        /// Biplanar Y′CbCr as decoded video delivers it.
        case yuv(luma: MTLTexture, chroma: MTLTexture, rows: [Vec4], chromaOffset: SIMD2<Float>)
    }

    public var pixels: Pixels
    /// Stored size of the frame, before any rotation flag is applied.
    public var storedWidth: Int
    public var storedHeight: Int
    /// Clockwise quarter turns needed to display the frame upright.
    public var quarterTurns: Int
    public var primaries: Primaries

    public init(pixels: Pixels, storedWidth: Int, storedHeight: Int, quarterTurns: Int = 0, primaries: Primaries = .rec709) {
        self.pixels = pixels
        self.storedWidth = storedWidth
        self.storedHeight = storedHeight
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.primaries = primaries
    }

    /// Size of the picture as it is displayed.
    public var displayWidth: Int { quarterTurns % 2 == 1 ? storedHeight : storedWidth }
    public var displayHeight: Int { quarterTurns % 2 == 1 ? storedWidth : storedHeight }
    public var aspect: Float { Float(displayWidth) / Float(max(displayHeight, 1)) }
}

/// Where the picture sits in the render target.
public struct ViewTransform: Equatable {
    /// Target pixels per picture pixel.
    public var scale: Double
    /// Target pixel position of the picture's top-left corner.
    public var originX: Double
    public var originY: Double

    public init(scale: Double, originX: Double, originY: Double) {
        self.scale = scale
        self.originX = originX
        self.originY = originY
    }

    /// The picture filling a target of exactly its own display size.
    public static let identity = ViewTransform(scale: 1, originX: 0, originY: 0)

    /// Scale and centre a picture inside a target, leaving `padding` pixels around it.
    public static func fit(imageWidth: Int, imageHeight: Int, targetWidth: Double, targetHeight: Double, padding: Double = 0) -> ViewTransform {
        let availW = max(targetWidth - padding * 2, 1), availH = max(targetHeight - padding * 2, 1)
        let s = min(availW / Double(max(imageWidth, 1)), availH / Double(max(imageHeight, 1)))
        return ViewTransform(
            scale: s,
            originX: (targetWidth - Double(imageWidth) * s) / 2,
            originY: (targetHeight - Double(imageHeight) * s) / 2)
    }
}

public struct FrameOptions {
    public var settings: GradeSettings
    /// Show the source without the grade (before/after).
    public var bypass = false
    /// Mask whose coverage is drawn over the picture.
    public var overlayMask: UUID?
    /// Changes the grain pattern from frame to frame.
    public var seed: Float = 0
    /// Amplitude of the output dither: about one code value of the target.
    public var ditherAmplitude: Float = 1.0 / 1023.0
    /// Grey level around the picture.
    public var background: Float = 0.11
    public var wantsHistogram = false

    public init(settings: GradeSettings) {
        self.settings = settings
    }
}

/// Luma and RGB histograms of the graded frame, 256 bins each, normalised to 0…1.
public struct Histogram: Equatable {
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]
    public var luma: [Float]

    public static let empty = Histogram(
        red: [Float](repeating: 0, count: 256), green: [Float](repeating: 0, count: 256),
        blue: [Float](repeating: 0, count: 256), luma: [Float](repeating: 0, count: 256))
}

/// The Metal pipeline: source frame + grade settings in, graded picture out.
///
/// A renderer owns its GPU resources and is not thread-safe; use one per thread
/// (the app has one for the viewer and creates another for each export).
public final class Renderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue

    private let library: MTLLibrary
    private let sampler: MTLSamplerState
    private var pipelines: [String: MTLRenderPipelineState] = [:]
    private let dummy2D: MTLTexture
    private let dummy3D: MTLTexture

    private var techTexture: MTLTexture?
    private var techInfo: LUTInfo?
    private var lookTexture: MTLTexture?
    private var lookInfo: LUTInfo?

    /// The lens table and what it was worked out for.
    private var lensTexture: MTLTexture?
    private var lensKey: (settings: LensSettings, aspect: Double)?

    private var smallTexture: MTLTexture?
    private var brightTexture: MTLTexture?
    private var smallLevels: [MTLTexture] = []
    private var brightLevels: [MTLTexture] = []
    private var glowTexture: MTLTexture?
    private var histogramBuffer: MTLBuffer?

    /// Longest side of the buffer the blur and glow effects are built from.
    public static let effectsBufferSize = 960

    /// Called on the main queue when a requested histogram is ready.
    public var onHistogram: ((Histogram) -> Void)?
    private var histogramInFlight = false

    public init(device: MTLDevice? = nil) throws {
        guard let dev = device ?? MTLCreateSystemDefaultDevice() else { throw RendererError.noDevice }
        self.device = dev
        guard let queue = dev.makeCommandQueue() else { throw RendererError.resource("command queue") }
        commandQueue = queue
        do {
            library = try dev.makeLibrary(source: Shaders.source, options: nil)
        } catch {
            throw RendererError.shaderCompilation(String(describing: error))
        }

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let s = dev.makeSamplerState(descriptor: sd) else { throw RendererError.resource("sampler") }
        sampler = s

        // Stand-ins bound wherever a pass has no real texture for a slot.
        let d2 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d2.usage = .shaderRead
        let d3 = MTLTextureDescriptor()
        d3.textureType = .type3D
        d3.pixelFormat = .rgba32Float
        d3.width = 2
        d3.height = 2
        d3.depth = 2
        d3.usage = .shaderRead
        guard let t2 = dev.makeTexture(descriptor: d2), let t3 = dev.makeTexture(descriptor: d3) else {
            throw RendererError.resource("placeholder textures")
        }
        dummy2D = t2
        dummy3D = t3
    }

    // MARK: - LUTs

    public func setTechLUT(_ lut: CubeLUT?) {
        techTexture = lut.flatMap { makeLUTTexture($0) }
        techInfo = techTexture != nil ? lut.map(LUTInfo.init) : nil
    }

    public func setLookLUT(_ lut: CubeLUT?) {
        lookTexture = lut.flatMap { makeLUTTexture($0) }
        lookInfo = lookTexture != nil ? lut.map(LUTInfo.init) : nil
    }

    private func makeLUTTexture(_ lut: CubeLUT) -> MTLTexture? {
        let n = lut.size
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba32Float
        d.width = n
        d.height = n
        d.depth = n
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        let count = n * n * n
        var rgba = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = lut.data[i * 3]
            rgba[i * 4 + 1] = lut.data[i * 3 + 1]
            rgba[i * 4 + 2] = lut.data[i * 3 + 2]
        }
        rgba.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: n * 16, bytesPerImage: n * n * 16)
        }
        return tex
    }

    // MARK: - Lens

    /// The table for straightening the lens, or nil when there is nothing to straighten.
    /// It takes well under a millisecond to work out, and only when the lens settings or
    /// the shape of the frame have changed.
    private func lensTable(for settings: LensSettings, source: FrameSource) throws -> MTLTexture? {
        guard settings.mode != .off else { return nil }
        let aspect = Double(source.storedWidth) / Double(max(source.storedHeight, 1))
        if let lensKey, lensKey.settings == settings, lensKey.aspect == aspect { return lensTexture }
        guard let map = LensMap(settings, aspect: aspect) else { return nil }
        let n = LensMap.size
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: n, height: n, mipmapped: false)
        d.usage = .shaderRead
        // A new texture each time: frames still being drawn go on using the old one.
        guard let table = device.makeTexture(descriptor: d) else { throw RendererError.resource("lens table") }
        map.points.withUnsafeBytes { raw in
            table.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0,
                          withBytes: raw.baseAddress!, bytesPerRow: n * MemoryLayout<Vec2>.stride)
        }
        lensTexture = table
        lensKey = (settings, aspect)
        return table
    }

    // MARK: - Pipelines and passes

    private func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let key = "\(fragment)#\(format.rawValue)"
        if let p = pipelines[key] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "evs_vertex")
        d.fragmentFunction = library.makeFunction(name: fragment)
        d.colorAttachments[0].pixelFormat = format
        guard d.vertexFunction != nil, d.fragmentFunction != nil else {
            throw RendererError.shaderCompilation("missing function \(fragment)")
        }
        let p = try device.makeRenderPipelineState(descriptor: d)
        pipelines[key] = p
        return p
    }

    /// Byte size of the shader's uniform block, read back from the compiled pipeline.
    /// Tests compare this with `GradeUniforms.byteCount`.
    public func shaderUniformSize() throws -> Int {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "evs_vertex")
        d.fragmentFunction = library.makeFunction(name: "evs_main_fragment")
        d.colorAttachments[0].pixelFormat = .rgba16Float
        var reflection: MTLRenderPipelineReflection?
        _ = try device.makeRenderPipelineState(descriptor: d, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
        for binding in reflection?.fragmentBindings ?? [] {
            if let b = binding as? MTLBufferBinding, binding.index == 0 {
                return b.bufferDataSize
            }
        }
        throw RendererError.resource("uniform reflection")
    }

    private func runPass(_ cb: MTLCommandBuffer, target: MTLTexture, fragment: String,
                         uniforms: GradeUniforms, textures: [MTLTexture?]) throws {
        let pso = try pipeline(fragment, target.pixelFormat)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else {
            throw RendererError.resource("render encoder")
        }
        enc.setRenderPipelineState(pso)
        uniforms.withBytes { raw in
            enc.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
        }
        for (i, t) in textures.enumerated() {
            enc.setFragmentTexture(t, index: i)
        }
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Deepest pyramid level the effects sample (the blur blends levels 6 and 7).
    static let maxPyramidLevel = 7

    private func makeTarget(width: Int, height: Int, mipmapped: Bool) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: mipmapped)
        if mipmapped {
            d.mipmapLevelCount = min(d.mipmapLevelCount, Renderer.maxPyramidLevel + 1)
        }
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// One single-level view per mip level, so a pass can read one level while writing the next.
    private func levelViews(of texture: MTLTexture) -> [MTLTexture] {
        (0..<texture.mipmapLevelCount).compactMap { level in
            texture.makeTextureView(pixelFormat: texture.pixelFormat, textureType: .type2D,
                                    levels: level..<(level + 1), slices: 0..<1)
        }
    }

    /// Fills every level below the base by repeatedly halving the one above it.
    ///
    /// Metal's `generateMipmaps` takes a single bilinear sample per output pixel, which
    /// skips whole rows and columns whenever a level has an odd size, so small
    /// highlights vanish from the deeper levels. The effects need every level to keep
    /// the picture's energy, hence this explicit chain.
    private func buildPyramid(_ cb: MTLCommandBuffer, views: [MTLTexture]) throws {
        guard views.count > 1 else { return }
        for level in 1..<views.count {
            var u = GradeUniforms()
            u[.viewA] = Vec4(1 / Float(views[level].width), 1 / Float(views[level].height), 0, 0)
            try runPass(cb, target: views[level], fragment: "evs_down_fragment", uniforms: u, textures: [views[level - 1]])
        }
    }

    /// Size of the effects buffer for a picture of the given display size.
    public static func effectsSize(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        let longest = max(displayWidth, displayHeight, 1)
        let s = min(1.0, Double(effectsBufferSize) / Double(longest))
        return (max(Int((Double(displayWidth) * s).rounded()), 1), max(Int((Double(displayHeight) * s).rounded()), 1))
    }

    private func ensureEffectTextures(width: Int, height: Int) throws {
        if let t = smallTexture, t.width == width, t.height == height { return }
        let gw = max(width / 2, 1), gh = max(height / 2, 1)
        guard let small = makeTarget(width: width, height: height, mipmapped: true),
              let bright = makeTarget(width: gw, height: gh, mipmapped: true),
              let glow = makeTarget(width: gw, height: gh, mipmapped: false) else {
            throw RendererError.resource("effects buffers")
        }
        smallTexture = small
        brightTexture = bright
        glowTexture = glow
        smallLevels = levelViews(of: small)
        brightLevels = levelViews(of: bright)
        guard smallLevels.count == small.mipmapLevelCount, brightLevels.count == bright.mipmapLevelCount else {
            smallTexture = nil
            throw RendererError.resource("effects pyramid")
        }
    }

    // MARK: - Rendering

    /// Builds the complete uniform block for a frame.
    public func uniforms(for source: FrameSource, options: FrameOptions, view: ViewTransform,
                         effectsSize: (width: Int, height: Int)) -> GradeUniforms {
        let context = GradeContext(
            aspect: source.aspect, sourcePrimaries: source.primaries,
            techLUT: techInfo, lookLUT: lookInfo)
        var u = GradeUniforms.make(settings: options.settings, context: context, overlayMask: options.overlayMask)

        var frameA = u[.frameA]
        frameA.y = options.bypass ? 1 : 0
        var chromaOffset = SIMD2<Float>(0, 0)
        switch source.pixels {
        case .rgb:
            frameA.z = 0
        case .yuv(_, _, let rows, let offset):
            frameA.z = 1
            u[.yuvR] = rows[0]
            u[.yuvG] = rows[1]
            u[.yuvB] = rows[2]
            chromaOffset = offset
        }
        u[.frameA] = frameA

        let dw = Double(source.displayWidth), dh = Double(source.displayHeight)
        let sx = 1 / (dw * view.scale), sy = 1 / (dh * view.scale)
        u[.viewA] = Vec4(Float(sx), Float(sy), Float(-view.originX * sx), Float(-view.originY * sy))
        u[.imageSize] = Vec4(Float(source.storedWidth), Float(source.storedHeight),
                             1 / Float(source.storedWidth), 1 / Float(source.storedHeight))
        u[.smallSize] = Vec4(Float(effectsSize.width), Float(effectsSize.height),
                             1 / Float(effectsSize.width), 1 / Float(effectsSize.height))
        var grain = u[.grainA]
        grain.z = options.seed
        grain.w = options.ditherAmplitude
        u[.grainA] = grain
        u[.outA] = Vec4(options.background, chromaOffset.x, chromaOffset.y, Float(source.quarterTurns))
        return u
    }

    /// Encodes every pass needed to draw `source` into `target`.
    public func encode(commandBuffer cb: MTLCommandBuffer, source: FrameSource, options: FrameOptions,
                       view: ViewTransform, target: MTLTexture) throws {
        let fx = Renderer.effectsSize(displayWidth: source.displayWidth, displayHeight: source.displayHeight)
        var u = uniforms(for: source, options: options, view: view, effectsSize: fx)
        let lens = try lensTable(for: options.settings.lens, source: source)
        u[.lensA] = Vec4(lens != nil ? 1 : 0, Float(LensMap.size), 0, 0)
        let lensTable = lens ?? dummy2D

        let texA: MTLTexture, texB: MTLTexture
        switch source.pixels {
        case .rgb(let t):
            texA = t
            texB = dummy2D
        case .yuv(let luma, let chroma, _, _):
            texA = luma
            texB = chroma
        }
        let tech = techTexture ?? dummy3D
        let look = lookTexture ?? dummy3D

        let glowOn = !options.bypass && options.settings.glow.amount > 0
        let blurOn = !options.bypass && options.settings.blurVignette.amount > 0
        let histogramOn = options.wantsHistogram && !histogramInFlight && onHistogram != nil
        let needsSmall = glowOn || blurOn || histogramOn

        if needsSmall {
            try ensureEffectTextures(width: fx.width, height: fx.height)
            guard let small = smallTexture, let bright = brightTexture, let glow = glowTexture else {
                throw RendererError.resource("effects buffers")
            }

            // The graded picture at reduced size, with no effects and no overlays.
            var su = u
            su[.viewA] = Vec4(1 / Float(fx.width), 1 / Float(fx.height), 0, 0)
            su[.glowA] = Vec4(0, 0, 0, 0)
            su[.blurVigA] = Vec4(0, 0, 0, 0)
            su[.vigA] = Vec4(0, 0, 0, 0)
            su[.grainA] = Vec4(0, 1, 0, 0)
            var sFrame = su[.frameA]
            sFrame.y = 0
            sFrame.w = -1
            su[.frameA] = sFrame
            try runPass(cb, target: smallLevels[0], fragment: "evs_main_fragment", uniforms: su,
                        textures: [texA, texB, tech, look, dummy2D, dummy2D, lensTable])
            try buildPyramid(cb, views: smallLevels)

            if glowOn {
                var gu = u
                gu[.viewA] = Vec4(1 / Float(bright.width), 1 / Float(bright.height), 0, 0)
                try runPass(cb, target: brightLevels[0], fragment: "evs_bright_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, small, dummy2D])
                try buildPyramid(cb, views: brightLevels)
                try runPass(cb, target: glow, fragment: "evs_glow_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, dummy2D, bright])
            }

            if histogramOn {
                encodeHistogramReadback(cb, small: small)
            }
        }

        try runPass(cb, target: target, fragment: "evs_main_fragment", uniforms: u,
                    textures: [texA, texB, tech, look,
                               blurOn ? smallTexture : dummy2D,
                               glowOn ? glowTexture : dummy2D,
                               lensTable])
    }

    /// Converts a rendered R′G′B′ texture into the two planes of a Y′CbCr pixel buffer.
    public func encodeYCbCr(commandBuffer cb: MTLCommandBuffer, rgb: MTLTexture, luma: MTLTexture,
                            chroma: MTLTexture, rows: [Vec4]) throws {
        var u = GradeUniforms()
        u[.toY] = rows[0]
        u[.toCb] = rows[1]
        u[.toCr] = rows[2]
        try runPass(cb, target: luma, fragment: "evs_luma_fragment", uniforms: u, textures: [rgb])
        try runPass(cb, target: chroma, fragment: "evs_chroma_fragment", uniforms: u, textures: [rgb])
    }

    // MARK: - Histogram

    private func encodeHistogramReadback(_ cb: MTLCommandBuffer, small: MTLTexture) {
        // Read a mip level around 240 px wide: plenty for a histogram, cheap to copy.
        var level = 0
        while level < small.mipmapLevelCount - 1 && (small.width >> level) > 256 { level += 1 }
        let w = max(small.width >> level, 1), h = max(small.height >> level, 1)
        let bytesPerRow = w * 8
        let length = bytesPerRow * h
        if histogramBuffer == nil || histogramBuffer!.length < length {
            histogramBuffer = device.makeBuffer(length: length, options: .storageModeShared)
        }
        guard let buffer = histogramBuffer, let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: small, sourceSlice: 0, sourceLevel: level,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        histogramInFlight = true
        let callback = onHistogram
        cb.addCompletedHandler { [weak self] _ in
            let count = w * h
            let ptr = buffer.contents().bindMemory(to: UInt16.self, capacity: count * 4)
            let histogram = Renderer.histogram(halfPixels: UnsafeBufferPointer(start: ptr, count: count * 4))
            DispatchQueue.main.async {
                self?.histogramInFlight = false
                callback?(histogram)
            }
        }
    }

    static func histogram(halfPixels: UnsafeBufferPointer<UInt16>) -> Histogram {
        var r = [Float](repeating: 0, count: 256), g = r, b = r, l = r
        let count = halfPixels.count / 4
        for i in 0..<count {
            let pr = HalfFloat.toFloat(halfPixels[i * 4])
            let pg = HalfFloat.toFloat(halfPixels[i * 4 + 1])
            let pb = HalfFloat.toFloat(halfPixels[i * 4 + 2])
            let luma = pr * 0.2126 + pg * 0.7152 + pb * 0.0722
            r[min(max(Int(pr * 255 + 0.5), 0), 255)] += 1
            g[min(max(Int(pg * 255 + 0.5), 0), 255)] += 1
            b[min(max(Int(pb * 255 + 0.5), 0), 255)] += 1
            l[min(max(Int(luma * 255 + 0.5), 0), 255)] += 1
        }
        // Normalise against the tallest interior bin so a clipped spike at either end
        // does not flatten everything else.
        var peak: Float = 1
        for i in 1..<255 { peak = max(peak, r[i], g[i], b[i], l[i]) }
        let s = 1 / peak
        func norm(_ a: [Float]) -> [Float] { a.map { min($0 * s, 1) } }
        return Histogram(red: norm(r), green: norm(g), blue: norm(b), luma: norm(l))
    }

    // MARK: - Convenience

    /// Creates a texture the renderer can draw a finished frame into and read back from.
    public func makeOutputTexture(width: Int, height: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw RendererError.resource("output texture") }
        return t
    }

    /// Renders one frame at its full display size and waits for it. Used for stills.
    public func renderImage(source: FrameSource, options: FrameOptions) throws -> MTLTexture {
        let target = try makeOutputTexture(width: source.displayWidth, height: source.displayHeight)
        guard let cb = commandQueue.makeCommandBuffer() else { throw RendererError.resource("command buffer") }
        try encode(commandBuffer: cb, source: source, options: options, view: .identity, target: target)
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw RendererError.resource("render failed: \(error.localizedDescription)") }
        return target
    }

    /// Reads an rgba16Float texture back as RGBA floats, top row first.
    public static func readPixels(_ texture: MTLTexture) -> [Float] {
        let w = texture.width, h = texture.height
        var half = [UInt16](repeating: 0, count: w * h * 4)
        half.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return half.map { HalfFloat.toFloat($0) }
    }

    /// Uploads RGBA float pixels (top row first) as an R′G′B′ source texture.
    public func makeSourceTexture(width: Int, height: Int, rgba: [Float], mipmapped: Bool = false) throws -> MTLTexture {
        precondition(rgba.count == width * height * 4)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: mipmapped)
        d.usage = mipmapped ? [.shaderRead, .renderTarget] : .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { throw RendererError.resource("source texture") }
        rgba.withUnsafeBytes { raw in
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: width * 16)
        }
        return t
    }
}
