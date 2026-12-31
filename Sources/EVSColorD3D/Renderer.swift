import CEVSWin
import EVSColorCore
import Foundation

/// One frame of source picture, ready for the GPU.
public struct FrameSource {
    public enum Pixels {
        /// R′G′B′ in a single texture (photos).
        case rgb(GPUTexture)
        /// Two-plane Y′CbCr as decoded video delivers it.
        case yuv(luma: GPUTexture, chroma: GPUTexture, rows: [Vec4], chromaOffset: SIMD2<Float>)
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

    /// The frame without its pixels.
    public var shape: FrameShape {
        var shape = FrameShape(storedWidth: storedWidth, storedHeight: storedHeight, quarterTurns: quarterTurns, primaries: primaries)
        if case .yuv(_, _, let rows, let offset) = pixels {
            shape.yuv = FrameShape.YUV(rows: rows, chromaOffset: offset)
        }
        return shape
    }

    /// Size of the picture as it is displayed.
    public var displayWidth: Int { shape.displayWidth }
    public var displayHeight: Int { shape.displayHeight }
    public var aspect: Float { shape.aspect }
}

/// The Direct3D pipeline: source frame + grade settings in, graded picture out. The twin
/// of the Mac's Metal renderer: the same passes in the same order, with the shaders made
/// from the same source and everything that is arithmetic shared (`FramePlan`).
///
/// A renderer owns its GPU resources and is not thread-safe, and neither is the device
/// it draws with: use one of each per thread.
public final class Renderer {
    public let device: GPUDevice

    private var techTexture: GPUTexture?
    private var techInfo: LUTInfo?
    private var lookTexture: GPUTexture?
    private var lookInfo: LUTInfo?

    /// The lens table and what it was worked out for.
    private var lensTexture: GPUTexture?
    private var lensKey: (settings: LensSettings, aspect: Double)?

    private var smallTexture: GPUTexture?
    private var brightTexture: GPUTexture?
    private var smallLevels: [GPUTexture] = []
    private var brightLevels: [GPUTexture] = []
    private var glowTexture: GPUTexture?
    private var hazeTexture: GPUTexture?

    /// The graded picture at the size it is shown, for the effects that need all of it, and
    /// a second one to work with.
    private var stage: [GPUTexture] = []
    private var stageLevels: [[GPUTexture]] = []
    /// The whole picture with every other effect, for a glitch to take apart.
    private var finished: GPUTexture?
    /// Small copies of the frames before this one, for the echo.
    private let history = FrameHistory()
    /// The file's frame with earlier ones on top, which the grade then starts from.
    private var echoStage: GPUTexture?
    private var echoLevels: [GPUTexture] = []

    /// Called, before `encode` returns, with the histogram of a frame that asked for one.
    public var onHistogram: ((Histogram) -> Void)?

    public init(device: GPUDevice? = nil) throws {
        self.device = try device ?? GPUDevice()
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

    private func makeLUTTexture(_ lut: CubeLUT) -> GPUTexture? {
        let n = lut.size
        guard let texture = device.makeTexture(width: n, height: n, depth: n, format: .rgba32Float) else { return nil }
        let count = n * n * n
        var rgba = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = lut.data[i * 3]
            rgba[i * 4 + 1] = lut.data[i * 3 + 1]
            rgba[i * 4 + 2] = lut.data[i * 3 + 2]
        }
        rgba.withUnsafeBytes { texture.write($0, rowBytes: n * 16) }
        return texture
    }

    // MARK: - Lens

    /// The table for straightening the lens, or nil when there is nothing to straighten.
    private func lensTable(for settings: LensSettings, source: FrameSource) throws -> GPUTexture? {
        guard settings.mode != .off else { return nil }
        let aspect = Double(source.storedWidth) / Double(max(source.storedHeight, 1))
        if let lensKey, lensKey.settings == settings, lensKey.aspect == aspect { return lensTexture }
        guard let map = LensMap(settings, aspect: aspect) else { return nil }
        let n = LensMap.size
        guard let table = device.makeTexture(width: n, height: n, format: .rg32Float) else {
            throw RendererError.resource("lens table")
        }
        map.points.withUnsafeBytes { table.write($0, rowBytes: n * MemoryLayout<Vec2>.stride) }
        lensTexture = table
        lensKey = (settings, aspect)
        return table
    }

    // MARK: - Shaders and passes

    /// Compiles every pass now, not when it is first drawn. Returns their names.
    @discardableResult
    public func compileAllShaders() throws -> [String] {
        try Shaders.hlslPasses.map {
            _ = try device.shader($0.name)
            return $0.name
        }
    }

    /// Byte size of the shader's uniform block, read back from the compiled shader.
    /// Tests compare this with `GradeUniforms.byteCount`.
    public func shaderUniformSize() throws -> Int {
        Int(evs_shader_uniform_bytes(try device.shader("evs_main_fragment")))
    }

    private func runPass(target: GPUTexture, fragment: String, uniforms: GradeUniforms, textures: [GPUTexture?],
                         marks: [Vec4]? = nil) throws {
        precondition(textures.count <= Int(EVS_TEXTURE_SLOTS))
        var pass = EVSPass()
        pass.target = target.pointer
        pass.shader = try device.shader(fragment)
        withUnsafeMutableBytes(of: &pass.textures) { raw in
            let slots = raw.bindMemory(to: OpaquePointer?.self)
            for (i, texture) in textures.enumerated() {
                slots[i] = texture?.pointer
            }
        }
        let rows = marks ?? []
        let drawn: Int32 = uniforms.withBytes { block in
            rows.withUnsafeBytes { list in
                pass.uniforms = block.baseAddress
                pass.uniformBytes = Int32(block.count)
                pass.marks = rows.isEmpty ? nil : list.baseAddress?.assumingMemoryBound(to: Float.self)
                pass.markRows = Int32(rows.count)
                return evs_gpu_draw(device.pointer, &pass)
            }
        }
        guard drawn != 0 else { throw RendererError.resource("pass \(fragment)") }
    }

    private func makeTarget(width: Int, height: Int, mipmapped: Bool) -> GPUTexture? {
        device.makeTexture(width: width, height: height, format: .rgba16Float,
                           levels: mipmapped ? FramePlan.maxPyramidLevel + 1 : 1, renderTarget: true)
    }

    /// Fills every level below the base by repeatedly halving the one above it, which
    /// keeps the picture's energy where a single sample for each pixel would drop rows.
    private func buildPyramid(views: [GPUTexture]) throws {
        guard views.count > 1 else { return }
        for level in 1..<views.count {
            var u = GradeUniforms()
            u[.viewA] = Vec4(1 / Float(views[level].width), 1 / Float(views[level].height), 0, 0)
            try runPass(target: views[level], fragment: "evs_down_fragment", uniforms: u, textures: [views[level - 1]])
        }
    }

    /// Size of the effects buffer for a picture of the given display size.
    public static func effectsSize(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        FramePlan.effectsSize(displayWidth: displayWidth, displayHeight: displayHeight)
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
        smallLevels = small.levelViews()
        brightLevels = bright.levelViews()
        guard smallLevels.count == small.mipmapLevelCount, brightLevels.count == bright.mipmapLevelCount else {
            smallTexture = nil
            throw RendererError.resource("effects pyramid")
        }
    }

    // MARK: - Rendering

    /// Builds the complete uniform block for a frame.
    public func uniforms(for source: FrameSource, options: FrameOptions, view: ViewTransform,
                         effectsSize: (width: Int, height: Int)) -> GradeUniforms {
        FramePlan.uniforms(for: source.shape, options: options, view: view, effectsSize: effectsSize,
                           techLUT: techInfo, lookLUT: lookInfo)
    }

    private func makeStage(_ grid: FramePlan.StageGrid, levels: Int) throws -> GPUTexture {
        guard let t = device.makeTexture(width: grid.width, height: grid.height, format: .rgba16Float,
                                         levels: max(levels, 1), renderTarget: true) else {
            throw RendererError.resource("prepared picture")
        }
        return t
    }

    /// Makes sure there are `count` prepared pictures to draw into, with enough smaller
    /// levels to read them at the effects buffer's size.
    private func ensureStage(_ grid: FramePlan.StageGrid, count: Int, levels: Int) throws {
        if let t = stage.first, t.width != grid.width || t.height != grid.height || t.mipmapLevelCount < levels {
            stage = []
            stageLevels = []
        }
        while stage.count < count {
            let t = try makeStage(grid, levels: levels)
            stage.append(t)
            stageLevels.append(t.levelViews())
        }
        if stage.count > count {
            stage.removeLast(stage.count - count)
            stageLevels.removeLast(stageLevels.count - count)
        }
    }

    /// Draws `source` into `target`, in as many passes as the settings call for.
    public func encode(source: FrameSource, options: FrameOptions, view: ViewTransform, target: GPUTexture) throws {
        let settings = options.settings
        let fx = Renderer.effectsSize(displayWidth: source.displayWidth, displayHeight: source.displayHeight)
        var u = uniforms(for: source, options: options, view: view, effectsSize: fx)
        let lensTable = try lensTable(for: settings.lens, source: source)
        u[.lensA] = Vec4(lensTable != nil ? 1 : 0, Float(LensMap.size), 0, 0)

        let texA: GPUTexture, texB: GPUTexture?
        switch source.pixels {
        case .rgb(let t):
            texA = t
            texB = nil
        case .yuv(let luma, let chroma, _, _):
            texA = luma
            texB = chroma
        }
        let tech = techTexture
        let look = lookTexture

        let glowOn = !options.bypass && settings.glow.isOn
        let hazeOn = !options.bypass && settings.haze.isOn
        let edgeBlurOn = !options.bypass && settings.blurVignette.isOn
        let histogramOn = options.wantsHistogram && onHistogram != nil
        let needsSmall = glowOn || hazeOn || edgeBlurOn || histogramOn
        let blurOn = !options.bypass && settings.blur.isOn
        let splitOn = !options.bypass && settings.colorSplit.isOn
        let glitchOn = !options.bypass && settings.glitch.isOn
        let marks = options.bypass ? [] : FramePlan.marks(options, aspect: Double(source.aspect))

        // The prepared picture is at most this many times larger than the effects buffer.
        let grid = FramePlan.StageGrid(source: source.shape, view: view)
        let shrink = Double(max(grid.width, grid.height)) / Double(max(fx.width, fx.height))
        let levels = needsSmall && shrink > 1.25 ? Int(log2(shrink).rounded(.up)) + 1 : 1

        // What the main pass starts from, and the texture that holds it.
        var start: Float = 0
        var prepared: GPUTexture?
        u[.stageMap] = grid.map
        u[.stageSize] = Vec4(Float(grid.width), Float(grid.height), 1 / Float(grid.width), 1 / Float(grid.height))

        // --- Echo: earlier frames over this one ---------------------------------------
        if !options.bypass, settings.echo.isOn, let time = options.time {
            let copies = try echoCopies(uniforms: u, textures: [texA, texB], source: source, echo: settings.echo, time: time)
            if !copies.isEmpty {
                let total = 1 + copies.reduce(0) { $0 + $1.weight }
                let w = (0..<EchoSettings.maxCopies).map { $0 < copies.count ? Float(copies[$0].weight) : 0 }
                if let t = echoStage, t.width == grid.width, t.height == grid.height, t.mipmapLevelCount >= levels {
                } else {
                    let t = try makeStage(grid, levels: levels)
                    echoStage = t
                    echoLevels = t.levelViews()
                }
                guard let t = echoStage else { throw RendererError.resource("echo") }
                var eu = u
                eu[.viewA] = grid.view
                eu[.echoA] = Vec4(Float(copies.count), w[0], w[1], w[2])
                eu[.echoB] = Vec4(w[3], w[4], w[5], Float(1 / total))
                let frames: [GPUTexture?] = (0..<EchoSettings.maxCopies).map { $0 < copies.count ? copies[$0].texture : nil }
                try runPass(target: echoLevels[0], fragment: "evs_echo_fragment", uniforms: eu,
                            textures: [texA, texB, nil, nil, nil, nil, lensTable] + frames)
                try buildPyramid(views: Array(echoLevels.prefix(levels)))
                start = 1
                prepared = t
            }
        } else if options.time == nil || !settings.echo.isOn {
            echoStage = nil
            echoLevels = []
            history.removeAll()
        }

        // --- The graded picture, for the effects that need all of it --------------------
        var smears = options.bypass ? [] : FramePlan.shakeSmear(options, aspect: Double(source.aspect), height: Double(grid.height)).map { [$0] } ?? []
        if blurOn {
            let reach = settings.blur.travel * FramePlan.blurReach(settings.blur, aspect: Double(source.aspect))
            smears.append(FramePlan.Smear(
                a: u[.blurA], b: u[.blurB], travel: settings.blur.travel,
                passes: FramePlan.blurPasses(reach: reach * Double(grid.height))))
        }
        if !smears.isEmpty || splitOn {
            try ensureStage(grid, count: smears.isEmpty ? 1 : 2, levels: levels)
            var pu = u
            pu[.viewA] = grid.view
            pu[.stageA] = Vec4(start, 1, 0, 0)
            try runPass(target: stageLevels[0][0], fragment: "evs_main_fragment", uniforms: pu,
                        textures: [texA, texB, tech, look, nil, nil, lensTable, prepared, nil], marks: [])
            var current = 0
            for smear in smears {
                for pass in 0..<smear.passes {
                    // The finest steps first: each pass smooths what the next one samples.
                    var bu = u
                    bu[.blurA] = smear.a
                    bu[.blurB] = smear.b
                    bu[.blurA].w = Float(smear.travel / pow(8, Double(smear.passes - pass)))
                    try runPass(target: stageLevels[1 - current][0], fragment: "evs_smear_fragment", uniforms: bu,
                                textures: [stageLevels[current][0]])
                    current = 1 - current
                }
            }
            try buildPyramid(views: Array(stageLevels[current].prefix(levels)))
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
            try runPass(target: smallLevels[0], fragment: "evs_main_fragment", uniforms: su,
                        textures: [texA, texB, tech, look, nil, nil, lensTable, prepared, nil], marks: [])
            try buildPyramid(views: smallLevels)

            var gu = u
            gu[.viewA] = Vec4(1 / Float(bright.width), 1 / Float(bright.height), 0, 0)
            if glowOn {
                try runPass(target: brightLevels[0], fragment: "evs_bright_fragment", uniforms: gu,
                            textures: [nil, nil, nil, nil, small, nil])
                try buildPyramid(views: brightLevels)
                gu[.hazeA].z = 1.2
                try runPass(target: glow, fragment: "evs_glow_fragment", uniforms: gu,
                            textures: [nil, nil, nil, nil, nil, bright])
            }
            if hazeOn, let haze = hazeTexture {
                // The same pyramid again, this time of all the light.
                try runPass(target: brightLevels[0], fragment: "evs_light_fragment", uniforms: gu,
                            textures: [nil, nil, nil, nil, small])
                try buildPyramid(views: brightLevels)
                gu[.hazeA].z = u[.hazeA].z
                gu[.glowA].w = u[.hazeA].y
                try runPass(target: haze, fragment: "evs_glow_fragment", uniforms: gu,
                            textures: [nil, nil, nil, nil, nil, bright])
            }

            if histogramOn {
                deliverHistogram(levels: smallLevels)
            }
        }

        let inputs = [texA, texB, tech, look,
                      edgeBlurOn ? smallTexture : nil,
                      glowOn ? glowTexture : nil,
                      lensTable, prepared,
                      hazeOn ? hazeTexture : nil]
        guard glitchOn else {
            finished = nil
            try runPass(target: target, fragment: "evs_main_fragment", uniforms: u, textures: inputs, marks: marks)
            return
        }
        if finished?.width != grid.width || finished?.height != grid.height {
            finished = try makeStage(grid, levels: 1)
        }
        guard let finished else { throw RendererError.resource("finished picture") }
        var fu = u
        fu[.viewA] = grid.view
        fu[.stageA].z = 1
        try runPass(target: finished, fragment: "evs_main_fragment", uniforms: fu, textures: inputs, marks: marks)
        try runPass(target: target, fragment: "evs_glitch_fragment", uniforms: u, textures: [finished])
    }

    // MARK: - Earlier frames

    /// True when the frames an echo needs at `time` are not all here, because the viewer
    /// jumped to a new place in the clip.
    public func needsEarlierFrames(for echo: EchoSettings, at time: Double, frameDuration: Double) -> Bool {
        // The exact frames, not ones next to them, so a paused picture is what gets
        // exported: a frame that began a whole frame earlier has been replaced since.
        let step = min(frameDuration - FrameHistory.sameFrame / 2, FramePlan.longestStep)
        return echo.isOn && FramePlan.echoTimes(echo, at: time).contains {
            $0 >= -FrameHistory.sameFrame && history.frame(at: $0, step: step) == nil
        }
    }

    /// Lets go of the kept frames, for when another clip is opened.
    public func forgetEarlierFrames() {
        history.removeAll()
    }

    /// Keeps a frame for the echoes of the ones after it.
    public func keep(_ source: FrameSource, time: Double, echo: EchoSettings, current: Double) throws {
        guard !history.contains(time) else { return }
        var options = FrameOptions(settings: GradeSettings())
        options.time = time
        let u = uniforms(for: source, options: options, view: .identity, effectsSize: (1, 1))
        try keep(uniforms: u, textures: Renderer.planes(source), source: source, echo: echo, time: time, current: current)
    }

    private static func planes(_ source: FrameSource) -> [GPUTexture?] {
        switch source.pixels {
        case .rgb(let t): return [t, nil]
        case .yuv(let luma, let chroma, _, _): return [luma, chroma]
        }
    }

    private func keep(uniforms u: GradeUniforms, textures: [GPUTexture?], source: FrameSource, echo: EchoSettings, time: Double,
                      current: Double) throws {
        let reach = echo.interval * Double(echo.copyCount)
        // Enough room for 60 frames a second; at higher rates some are passed over.
        let size = FrameHistory.copySize(width: source.storedWidth, height: source.storedHeight, count: Int((reach + 0.2) * 60) + 1)
        guard let copy = history.makeRoom(for: time, current: current, reach: reach, width: size.width, height: size.height, device: device) else {
            throw RendererError.resource("earlier frames")
        }
        var ku = u
        ku[.viewA] = Vec4(1 / Float(copy.width), 1 / Float(copy.height), 0, 0)
        try runPass(target: copy, fragment: "evs_keep_fragment", uniforms: ku, textures: textures)
    }

    /// The earlier frames to show with the one at `time`, newest first, and how strongly.
    /// Near the start of the clip, or right after a jump, there are fewer of them.
    private func echoCopies(uniforms u: GradeUniforms, textures: [GPUTexture?], source: FrameSource, echo: EchoSettings,
                            time: Double) throws -> [(texture: GPUTexture, weight: Double)] {
        if !history.contains(time), !history.hasNeighbour(before: time) {
            try keep(uniforms: u, textures: textures, source: source, echo: echo, time: time, current: time)
        }
        return zip(FramePlan.echoTimes(echo, at: time), echo.weights).compactMap { moment, weight in
            history.frame(at: moment, step: FramePlan.longestStep).map { ($0, weight) }
        }
    }

    /// Converts a rendered R′G′B′ texture into the two planes of a Y′CbCr frame.
    public func encodeYCbCr(rgb: GPUTexture, luma: GPUTexture, chroma: GPUTexture, rows: [Vec4]) throws {
        var u = GradeUniforms()
        u[.toY] = rows[0]
        u[.toCb] = rows[1]
        u[.toCr] = rows[2]
        try runPass(target: luma, fragment: "evs_luma_fragment", uniforms: u, textures: [rgb])
        try runPass(target: chroma, fragment: "evs_chroma_fragment", uniforms: u, textures: [rgb])
    }

    // MARK: - Histogram

    private func deliverHistogram(levels: [GPUTexture]) {
        // A level around 240 pixels wide: plenty for a histogram, cheap to copy.
        var level = 0
        while level < levels.count - 1 && levels[level].width > 256 { level += 1 }
        guard let half = levels[level].halfPixels() else { return }
        let histogram = half.withUnsafeBufferPointer { Histogram.of(halfPixels: $0) }
        onHistogram?(histogram)
    }

    // MARK: - Convenience

    /// Creates a texture the renderer can draw a finished frame into and read back from.
    public func makeOutputTexture(width: Int, height: Int) throws -> GPUTexture {
        guard let t = device.makeTexture(width: width, height: height, format: .rgba16Float, renderTarget: true) else {
            throw RendererError.resource("output texture")
        }
        return t
    }

    /// Renders one frame at its full display size. Used for stills.
    public func renderImage(source: FrameSource, options: FrameOptions) throws -> GPUTexture {
        let target = try makeOutputTexture(width: source.displayWidth, height: source.displayHeight)
        try encode(source: source, options: options, view: .identity, target: target)
        return target
    }

    /// Reads an rgba16Float texture back as RGBA floats, top row first.
    public static func readPixels(_ texture: GPUTexture) -> [Float] {
        (texture.halfPixels() ?? []).map { HalfFloat.toFloat($0) }
    }

    /// Uploads RGBA float pixels (top row first) as an R′G′B′ source texture.
    public func makeSourceTexture(width: Int, height: Int, rgba: [Float], mipmapped: Bool = false) throws -> GPUTexture {
        precondition(rgba.count == width * height * 4)
        guard let t = device.makeTexture(width: width, height: height, format: .rgba32Float, levels: mipmapped ? 0 : 1) else {
            throw RendererError.resource("source texture")
        }
        rgba.withUnsafeBytes { t.write($0, rowBytes: width * 16) }
        if mipmapped {
            t.makeLevels()
        }
        return t
    }
}
