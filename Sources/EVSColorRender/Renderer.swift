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
    /// Keeps the camera still, whatever shakes it: to work on a mask, whose handles belong
    /// to the picture.
    public var holdStill = false
    /// Seconds from the start of the clip to this frame, or nil for a photo. Everything
    /// that changes from frame to frame follows from it, so a frame looks the same in the
    /// viewer and in the exported file.
    public var time: Double?
    /// Seconds on the clock when this frame is shown, where a change of speed makes that
    /// another time than `time`. What moves by itself (a shaking camera, dirt, a glitch,
    /// grain) goes by the clock, so slow motion does not slow it down as well. Nil when
    /// the clip plays as it was shot.
    public var played: Double?
    /// Amplitude of the output dither: about one code value of the target.
    public var ditherAmplitude: Float = 1.0 / 1023.0
    /// Grey level around the picture.
    public var background: Float = 0.11
    public var wantsHistogram = false

    public init(settings: GradeSettings) {
        self.settings = settings
    }

    /// The time to work out movement from: also for a photo, or a frame whose time is unknown.
    var moment: Double {
        guard let time = played ?? time, time.isFinite else { return 0 }
        return max(time, 0)
    }

    /// A whole number of its own for every frame of a clip.
    var frameNumber: Int {
        Int((moment * 1000).rounded()) % 1_000_000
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
    private var hazeTexture: MTLTexture?
    private var histogramBuffer: MTLBuffer?

    /// The graded picture at the size it is shown, for the effects that need all of it, and
    /// a second one to work with.
    private var stage: [MTLTexture] = []
    private var stageLevels: [[MTLTexture]] = []
    /// The file's frame with earlier ones on top, which the grade then starts from.
    private var echoStage: MTLTexture?
    private var echoLevels: [MTLTexture] = []
    /// The whole picture with every other effect, for a glitch to take apart.
    private var finished: MTLTexture?
    private let history = FrameHistory()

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
                         uniforms: GradeUniforms, textures: [MTLTexture?], marks: [Vec4]? = nil) throws {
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
        if let marks {
            // The shader looks at as many as the uniforms say, but something must be bound.
            (marks.isEmpty ? [Vec4(0, 0, 0, 0)] : marks).withUnsafeBytes { raw in
                enc.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 1)
            }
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

    private func ensureEffectTextures(width: Int, height: Int, haze: Bool) throws {
        defer {
            if !haze { hazeTexture = nil }
        }
        if haze, hazeTexture?.width != max(width / 2, 1) || hazeTexture?.height != max(height / 2, 1) {
            hazeTexture = makeTarget(width: max(width / 2, 1), height: max(height / 2, 1), mipmapped: false)
            guard hazeTexture != nil else { throw RendererError.resource("haze") }
        }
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

    /// What moves by itself, at this moment of the clip. A photo has no time: the camera
    /// stands still, and a glitch shows in full.
    private func addMotion(to u: inout GradeUniforms, options: FrameOptions, aspect: Double) {
        let s = options.settings
        let time = options.moment
        if options.time != nil, !options.holdStill, s.shake.isOn || s.film.isOn {
            let pose = EffectMotion.pose(s, at: time)
            let shown = EffectMotion.crop(for: EffectMotion.furthest(s), aspect: aspect)
            u[.poseA] = Vec4(Float(pose.x), Float(pose.y), Float(cos(pose.angle) * shown), Float(sin(pose.angle) * shown))
            u[.poseB] = Vec4(1, 0, 0, 0)
        }
        u[.filmA] = Vec4(
            options.time == nil ? 0 : Float(EffectMotion.flicker(s.film, at: time)),
            Float(EffectMotion.filmMarks(s.film, at: time, aspect: aspect).count),
            Float(EffectMotion.leaks(s.leaks, at: time, aspect: aspect).count), 0)
        if s.glitch.isOn {
            let burst = options.time == nil
                ? EffectMotion.Burst(strength: 0.8, pattern: 7919 * Int(s.glitch.variation.rounded()) % 100_003)
                : EffectMotion.burst(s.glitch, at: time)
            let amount = s.glitch.amount / 100
            u[.glitchA] = Vec4(
                Float(burst.strength * pow(amount, 0.8)), Float(burst.pattern),
                Float(GlitchStyle.allCases.firstIndex(of: s.glitch.style) ?? 0), Float(amount))
            // Kept small enough for the shader's single precision.
            u[.glitchB] = Vec4(
                Float(time.truncatingRemainder(dividingBy: 1000)), Float(options.frameNumber),
                Float((s.glitch.variation.rounded() * 0.618).truncatingRemainder(dividingBy: 1)),
                Float(EffectMotion.scale(s.glitch.size)))
        }
    }

    /// The dirt on the film, three rows of numbers for each mark, and then the leaks, two
    /// rows each.
    static func marks(_ options: FrameOptions, aspect: Double) -> [Vec4] {
        let time = options.moment
        var rows: [Vec4] = []
        for m in EffectMotion.filmMarks(options.settings.film, at: time, aspect: aspect) {
            rows.append(Vec4(Float(m.x), Float(m.y), Float(m.size), Float(m.angle)))
            rows.append(Vec4(Float(m.kind.rawValue), Float(m.bend), Float(m.strength), Float(m.seed)))
            rows.append(Vec4(Float(m.width), Float(m.tone), 0, 0))
        }
        for (i, l) in EffectMotion.leaks(options.settings.leaks, at: time, aspect: aspect).enumerated() {
            rows.append(Vec4(Float(l.x), Float(l.y), Float(cos(l.angle)), Float(sin(l.angle))))
            rows.append(Vec4(Float(1 / l.length), Float(1 / l.width), Float(l.strength), Float(i) * 2.4 + Float(options.settings.leaks.variation.rounded())))
        }
        return rows
    }

    /// Time the shutter is open, for the blur of a camera shake.
    static let shutter = 1.0 / 60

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
        // The grain moves on by whole grains, few enough that positions stay exact.
        var grain = u[.grainA]
        grain.z = Float(options.frameNumber % 1021)
        grain.w = options.ditherAmplitude
        u[.grainA] = grain
        // Noise keeps its size against the picture, whatever the resolution.
        var noise = u[.noiseA]
        noise.y *= Float(max(dh / 1080, 1))
        noise.w = Float(options.frameNumber)
        u[.noiseA] = noise
        u[.noiseB] = Vec4(Float(1 / max(view.scale, 1e-6)), 0, 0, 0)
        if !options.bypass {
            addMotion(to: &u, options: options, aspect: Double(source.aspect))
        }
        u[.outA] = Vec4(options.background, chromaOffset.x, chromaOffset.y, Float(source.quarterTurns))
        return u
    }

    /// The grid a prepared picture is drawn on.
    struct StageGrid: Equatable {
        var width: Int
        var height: Int
        /// Pixel of the prepared texture → picture uv, like `viewA`.
        var view: Vec4
        /// Picture uv → uv in the prepared texture, like `stageMap`.
        var map: Vec4

        /// A picture shown smaller than it is gets prepared on the target's own pixels, so
        /// reading it back changes nothing. Zoomed in, it is prepared at its own size.
        init(source: FrameSource, view: ViewTransform) {
            let dw = Double(source.displayWidth), dh = Double(source.displayHeight)
            guard view.scale < 1 || view.originX != 0 || view.originY != 0, view.scale <= 1 else {
                width = source.displayWidth
                height = source.displayHeight
                self.view = Vec4(Float(1 / dw), Float(1 / dh), 0, 0)
                map = Vec4(1, 1, 0, 0)
                return
            }
            let w = dw * view.scale, h = dh * view.scale
            let left = view.originX - view.originX.rounded(.down), top = view.originY - view.originY.rounded(.down)
            width = max(Int((left + w - 0.001).rounded(.up)), 1)
            height = max(Int((top + h - 0.001).rounded(.up)), 1)
            self.view = Vec4(Float(1 / w), Float(1 / h), Float(-left / w), Float(-top / h))
            map = Vec4(Float(w / Double(width)), Float(h / Double(height)), Float(left / Double(width)), Float(top / Double(height)))
        }
    }

    private func makeStage(_ grid: StageGrid, levels: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: grid.width, height: grid.height, mipmapped: levels > 1)
        d.mipmapLevelCount = min(d.mipmapLevelCount, levels)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw RendererError.resource("prepared picture") }
        return t
    }

    /// Makes sure there are `count` prepared pictures to draw into, with enough smaller
    /// levels to read them at the effects buffer's size.
    private func ensureStage(_ grid: StageGrid, count: Int, levels: Int) throws {
        if let t = stage.first, t.width != grid.width || t.height != grid.height || t.mipmapLevelCount < levels {
            stage = []
            stageLevels = []
        }
        while stage.count < count {
            let t = try makeStage(grid, levels: levels)
            stage.append(t)
            stageLevels.append(levelViews(of: t))
        }
        if stage.count > count {
            stage.removeLast(stage.count - count)
            stageLevels.removeLast(stageLevels.count - count)
        }
    }

    /// Passes of eight samples each that a blur takes to be smooth, when it moves the
    /// picture by at most `reach` pixels.
    static func blurPasses(reach: Double) -> Int {
        reach <= 8 ? 1 : reach <= 64 ? 2 : reach <= 800 ? 3 : 4
    }

    /// Encodes every pass needed to draw `source` into `target`.
    public func encode(commandBuffer cb: MTLCommandBuffer, source: FrameSource, options: FrameOptions,
                       view: ViewTransform, target: MTLTexture) throws {
        let settings = options.settings
        let fx = Renderer.effectsSize(displayWidth: source.displayWidth, displayHeight: source.displayHeight)
        var u = uniforms(for: source, options: options, view: view, effectsSize: fx)
        let lens = try lensTable(for: settings.lens, source: source)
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

        let glowOn = !options.bypass && settings.glow.isOn
        let hazeOn = !options.bypass && settings.haze.isOn
        let edgeBlurOn = !options.bypass && settings.blurVignette.isOn
        let histogramOn = options.wantsHistogram && !histogramInFlight && onHistogram != nil
        let needsSmall = glowOn || hazeOn || edgeBlurOn || histogramOn
        let blurOn = !options.bypass && settings.blur.isOn
        let splitOn = !options.bypass && settings.colorSplit.isOn
        let glitchOn = !options.bypass && settings.glitch.isOn
        let marks = options.bypass ? [] : Renderer.marks(options, aspect: Double(source.aspect))

        // The prepared picture is at most this many times larger than the effects buffer.
        let grid = StageGrid(source: source, view: view)
        let shrink = Double(max(grid.width, grid.height)) / Double(max(fx.width, fx.height))
        let levels = needsSmall && shrink > 1.25 ? Int(log2(shrink).rounded(.up)) + 1 : 1

        // What the main pass starts from, and the texture that holds it.
        var start: Float = 0
        var prepared = dummy2D
        u[.stageMap] = grid.map
        u[.stageSize] = Vec4(Float(grid.width), Float(grid.height), 1 / Float(grid.width), 1 / Float(grid.height))

        // --- Echo: earlier frames over this one ---------------------------------------
        if !options.bypass, settings.echo.isOn, let time = options.time {
            let copies = try echoCopies(cb, uniforms: u, textures: [texA, texB], source: source, echo: settings.echo, time: time)
            if !copies.isEmpty {
                let total = 1 + copies.reduce(0) { $0 + $1.weight }
                let w = (0..<EchoSettings.maxCopies).map { $0 < copies.count ? Float(copies[$0].weight) : 0 }
                if let t = echoStage, t.width == grid.width, t.height == grid.height, t.mipmapLevelCount >= levels {
                } else {
                    let t = try makeStage(grid, levels: levels)
                    echoStage = t
                    echoLevels = levelViews(of: t)
                }
                guard let t = echoStage else { throw RendererError.resource("echo") }
                var eu = u
                eu[.viewA] = grid.view
                eu[.echoA] = Vec4(Float(copies.count), w[0], w[1], w[2])
                eu[.echoB] = Vec4(w[3], w[4], w[5], Float(1 / total))
                let frames = (0..<EchoSettings.maxCopies).map { $0 < copies.count ? copies[$0].texture : dummy2D }
                try runPass(cb, target: echoLevels[0], fragment: "evs_echo_fragment", uniforms: eu,
                            textures: [texA, texB, nil, nil, nil, nil, lensTable] + frames)
                try buildPyramid(cb, views: Array(echoLevels.prefix(levels)))
                start = 1
                prepared = t
            }
        } else if options.time == nil || !settings.echo.isOn {
            echoStage = nil
            echoLevels = []
            history.removeAll()
        }

        // --- The graded picture, for the effects that need all of it --------------------
        var smears = options.bypass ? [] : shakeSmear(options, aspect: Double(source.aspect), height: Double(grid.height)).map { [$0] } ?? []
        if blurOn {
            let reach = settings.blur.travel * blurReach(settings.blur, aspect: Double(source.aspect))
            smears.append(Smear(
                a: u[.blurA], b: u[.blurB], travel: settings.blur.travel,
                passes: Renderer.blurPasses(reach: reach * Double(grid.height))))
        }
        if !smears.isEmpty || splitOn {
            try ensureStage(grid, count: smears.isEmpty ? 1 : 2, levels: levels)
            var pu = u
            pu[.viewA] = grid.view
            pu[.stageA] = Vec4(start, 1, 0, 0)
            try runPass(cb, target: stageLevels[0][0], fragment: "evs_main_fragment", uniforms: pu,
                        textures: [texA, texB, tech, look, dummy2D, dummy2D, lensTable, prepared, dummy2D], marks: [])
            var current = 0
            for smear in smears {
                for pass in 0..<smear.passes {
                    // The finest steps first: each pass smooths what the next one samples.
                    var bu = u
                    bu[.blurA] = smear.a
                    bu[.blurB] = smear.b
                    bu[.blurA].w = Float(smear.travel / pow(8, Double(smear.passes - pass)))
                    try runPass(cb, target: stageLevels[1 - current][0], fragment: "evs_smear_fragment", uniforms: bu,
                                textures: [stageLevels[current][0]])
                    current = 1 - current
                }
            }
            try buildPyramid(cb, views: Array(stageLevels[current].prefix(levels)))
            start = 2
            prepared = stage[current]
        } else if !stage.isEmpty {
            stage = []
            stageLevels = []
        }
        u[.stageA] = Vec4(start, 0, 0, 0)

        if needsSmall {
            try ensureEffectTextures(width: fx.width, height: fx.height, haze: hazeOn)
            guard let small = smallTexture, let bright = brightTexture, let glow = glowTexture else {
                throw RendererError.resource("effects buffers")
            }

            // The picture so far at reduced size, with no further effects and no overlays.
            var su = u
            su[.viewA] = Vec4(1 / Float(fx.width), 1 / Float(fx.height), 0, 0)
            su[.glowA] = Vec4(0, 0, 0, 0)
            su[.hazeA] = Vec4(0, 0, 0, 0)
            su[.blurVigA] = Vec4(0, 0, 0, 0)
            su[.vigA] = Vec4(0, 0, 0, 0)
            su[.splitA] = Vec4(0, 0, 0, 0)
            su[.noiseA] = Vec4(0, 1, 0, 0)
            su[.grainA] = Vec4(0, 1, 0, 0)
            su[.filmA] = Vec4(0, 0, 0, 0)
            var sFrame = su[.frameA]
            sFrame.y = 0
            sFrame.w = -1
            su[.frameA] = sFrame
            try runPass(cb, target: smallLevels[0], fragment: "evs_main_fragment", uniforms: su,
                        textures: [texA, texB, tech, look, dummy2D, dummy2D, lensTable, prepared, dummy2D], marks: [])
            try buildPyramid(cb, views: smallLevels)

            var gu = u
            gu[.viewA] = Vec4(1 / Float(bright.width), 1 / Float(bright.height), 0, 0)
            if glowOn {
                try runPass(cb, target: brightLevels[0], fragment: "evs_bright_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, small, dummy2D])
                try buildPyramid(cb, views: brightLevels)
                gu[.hazeA].z = 1.2
                try runPass(cb, target: glow, fragment: "evs_glow_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, dummy2D, bright])
            }
            if hazeOn, let haze = hazeTexture {
                // The same pyramid again, this time of all the light.
                try runPass(cb, target: brightLevels[0], fragment: "evs_light_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, small])
                try buildPyramid(cb, views: brightLevels)
                gu[.hazeA].z = u[.hazeA].z
                gu[.glowA].w = u[.hazeA].y
                try runPass(cb, target: haze, fragment: "evs_glow_fragment", uniforms: gu,
                            textures: [dummy2D, dummy2D, dummy3D, dummy3D, dummy2D, bright])
            }

            if histogramOn {
                encodeHistogramReadback(cb, small: small)
            }
        }

        let inputs = [texA, texB, tech, look,
                      edgeBlurOn ? smallTexture : dummy2D,
                      glowOn ? glowTexture : dummy2D,
                      lensTable, prepared,
                      hazeOn ? hazeTexture : dummy2D]
        guard glitchOn else {
            finished = nil
            try runPass(cb, target: target, fragment: "evs_main_fragment", uniforms: u, textures: inputs, marks: marks)
            return
        }
        if finished?.width != grid.width || finished?.height != grid.height {
            finished = try makeStage(grid, levels: 1)
        }
        guard let finished else { throw RendererError.resource("finished picture") }
        var fu = u
        fu[.viewA] = grid.view
        fu[.stageA].z = 1
        try runPass(cb, target: finished, fragment: "evs_main_fragment", uniforms: fu, textures: inputs, marks: marks)
        try runPass(cb, target: target, fragment: "evs_glitch_fragment", uniforms: u, textures: [finished])
    }

    /// One smooth blur along a movement, in a number of passes.
    private struct Smear {
        /// What the shader gets as `blurA` and `blurB`.
        var a: Vec4
        var b: Vec4
        var travel: Double
        var passes: Int
    }

    /// The blur a shaken camera leaves in this frame: how far it moves while the shutter
    /// is open. Nil when that is less than a pixel.
    private func shakeSmear(_ options: FrameOptions, aspect: Double, height: Double) -> Smear? {
        let shake = options.settings.shake
        guard shake.isOn, !options.holdStill, options.time != nil else { return nil }
        let time = options.moment
        let half = Renderer.shutter / 2
        let from = EffectMotion.shake(shake, at: time - half), to = EffectMotion.shake(shake, at: time + half)
        let shown = EffectMotion.crop(for: EffectMotion.furthest(options.settings), aspect: aspect)
        let x = (to.x - from.x) / shown, y = (to.y - from.y) / shown, turn = to.angle - from.angle
        let reach = ((x * x + y * y).squareRoot() + abs(turn) * 0.5 * (aspect * aspect + 1).squareRoot()) * height
        guard reach > 0.75 else { return nil }
        return Smear(a: Vec4(0.5, 0.5, 3, 0), b: Vec4(Float(x), Float(y), Float(turn), 0), travel: 1,
                     passes: Renderer.blurPasses(reach: reach))
    }

    /// The furthest any point is from the still point of a blur, in picture heights: what
    /// its travel is multiplied by to give a distance.
    private func blurReach(_ blur: BlurSettings, aspect: Double) -> Double {
        guard blur.style.hasCenter else { return 1 }
        let x = max(abs(blur.centerX), abs(1 - blur.centerX)) * aspect
        let y = max(abs(blur.centerY), abs(1 - blur.centerY))
        return (x * x + y * y).squareRoot()
    }

    // MARK: - Earlier frames

    /// Times of the earlier frames an echo shows.
    public static func echoTimes(_ echo: EchoSettings, at time: Double) -> [Double] {
        (1...echo.copyCount).map { time - Double($0) * echo.interval }
    }

    /// Longest time between two frames that still counts as the clip simply running on.
    private static let longestStep = 0.07

    /// True when the frames an echo needs at `time` are not all here, because the viewer
    /// jumped to a new place in the clip.
    public func needsEarlierFrames(for echo: EchoSettings, at time: Double, frameDuration: Double) -> Bool {
        // The exact frames, not ones next to them, so a paused picture is what gets
        // exported: a frame that began a whole frame earlier has been replaced since.
        let step = min(frameDuration - FrameHistory.sameFrame / 2, Renderer.longestStep)
        return echo.isOn && Renderer.echoTimes(echo, at: time).contains {
            $0 >= -FrameHistory.sameFrame && history.frame(at: $0, step: step) == nil
        }
    }

    /// Lets go of the kept frames, for when another clip is opened.
    public func forgetEarlierFrames() {
        history.removeAll()
    }

    /// Keeps a frame for the echoes of the ones after it.
    public func keep(_ source: FrameSource, time: Double, echo: EchoSettings, current: Double, commandBuffer cb: MTLCommandBuffer) throws {
        guard !history.contains(time) else { return }
        var options = FrameOptions(settings: GradeSettings())
        options.time = time
        let u = uniforms(for: source, options: options, view: .identity, effectsSize: (1, 1))
        try keep(cb, uniforms: u, textures: Renderer.planes(source, or: dummy2D), source: source, echo: echo, time: time, current: current)
    }

    private static func planes(_ source: FrameSource, or stand: MTLTexture) -> [MTLTexture] {
        switch source.pixels {
        case .rgb(let t): return [t, stand]
        case .yuv(let luma, let chroma, _, _): return [luma, chroma]
        }
    }

    private func keep(_ cb: MTLCommandBuffer, uniforms u: GradeUniforms, textures: [MTLTexture], source: FrameSource,
                      echo: EchoSettings, time: Double, current: Double) throws {
        let reach = echo.interval * Double(echo.copyCount)
        // Enough room for 60 frames a second; at higher rates some are passed over.
        let size = FrameHistory.copySize(width: source.storedWidth, height: source.storedHeight, count: Int((reach + 0.2) * 60) + 1)
        guard let copy = history.makeRoom(for: time, current: current, reach: reach, width: size.width, height: size.height, device: device) else {
            throw RendererError.resource("earlier frames")
        }
        var ku = u
        ku[.viewA] = Vec4(1 / Float(copy.width), 1 / Float(copy.height), 0, 0)
        try runPass(cb, target: copy, fragment: "evs_keep_fragment", uniforms: ku, textures: textures)
    }

    /// The earlier frames to show with the one at `time`, newest first, and how strongly.
    /// Near the start of the clip, or right after a jump, there are fewer of them.
    private func echoCopies(_ cb: MTLCommandBuffer, uniforms u: GradeUniforms, textures: [MTLTexture], source: FrameSource,
                            echo: EchoSettings, time: Double) throws -> [(texture: MTLTexture, weight: Double)] {
        if !history.contains(time), !history.hasNeighbour(before: time) {
            try keep(cb, uniforms: u, textures: textures, source: source, echo: echo, time: time, current: time)
        }
        return zip(Renderer.echoTimes(echo, at: time), echo.weights).compactMap { moment, weight in
            history.frame(at: moment, step: Renderer.longestStep).map { ($0, weight) }
        }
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
