import AVFoundation
import CoreVideo
import EVSColorCore
import Foundation
import Metal
import VideoToolbox

/// Capability probe. Used by the test-suite to report what the current machine's
/// GPU and encoders can do, so failures elsewhere are easier to interpret.
public enum MetalProbe {
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; };
    vertex VOut probe_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }
    fragment float4 probe_fragment(VOut in [[stage_in]]) {
        return float4(in.uv.x, in.uv.y, 0.25, 1.0);
    }
    """

    public static func run() -> [String] {
        var lines: [String] = []
        guard let device = MTLCreateSystemDefaultDevice() else {
            return ["metal: NO DEVICE"]
        }
        lines.append("metal: \(device.name)")
        lines.append("apple-family: apple7=\(device.supportsFamily(.apple7)) mac2=\(device.supportsFamily(.mac2))")

        // Runtime shader compilation + render into a half-float target + mip generation + readback.
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            let pd = MTLRenderPipelineDescriptor()
            pd.vertexFunction = lib.makeFunction(name: "probe_vertex")
            pd.fragmentFunction = lib.makeFunction(name: "probe_fragment")
            pd.colorAttachments[0].pixelFormat = .rgba16Float
            let pso = try device.makeRenderPipelineState(descriptor: pd)

            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 8, height: 8, mipmapped: true)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .shared
            guard let tex = device.makeTexture(descriptor: td),
                  let queue = device.makeCommandQueue(),
                  let cb = queue.makeCommandBuffer() else {
                lines.append("render: could not create texture/queue")
                return lines
            }
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = tex
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(pso)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            if let blit = cb.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: tex)
                blit.endEncoding()
            }
            cb.commit()
            cb.waitUntilCompleted()
            var px = [UInt16](repeating: 0, count: 8 * 8 * 4)
            px.withUnsafeMutableBytes { raw in
                tex.getBytes(raw.baseAddress!, bytesPerRow: 8 * 4 * 2,
                             from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
            }
            let r = HalfFloat.toFloat(px[0]), g = HalfFloat.toFloat(px[1]), b = HalfFloat.toFloat(px[2])
            lines.append(String(format: "render: ok first=(%.4f, %.4f, %.4f) status=%d", r, g, b, cb.status.rawValue))
        } catch {
            lines.append("render: ERROR \(error)")
        }

        // 3D texture.
        let d3 = MTLTextureDescriptor()
        d3.textureType = .type3D
        d3.pixelFormat = .rgba16Float
        d3.width = 4
        d3.height = 4
        d3.depth = 4
        d3.usage = .shaderRead
        lines.append("texture3d: \(device.makeTexture(descriptor: d3) != nil ? "ok" : "FAILED")")

        // Pixel-buffer backed textures (zero-copy path).
        for (name, fmt, yFmt, cFmt) in [
            ("x420", kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, MTLPixelFormat.r16Unorm, MTLPixelFormat.rg16Unorm),
            ("420v", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, MTLPixelFormat.r8Unorm, MTLPixelFormat.rg8Unorm),
        ] {
            lines.append("cvmetal \(name): \(probePixelBuffer(device: device, format: fmt, lumaFormat: yFmt, chromaFormat: cFmt))")
        }

        // Encoders.
        let tmp = FileManager.default.temporaryDirectory
        let cases: [(String, AVVideoCodecType, OSType, [String: Any])] = [
            ("prores422", .proRes422, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, [:]),
            ("hevc-main10", .hevc, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             [AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String]]),
            ("hevc-8bit", .hevc, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [:]),
            ("h264", .h264, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [:]),
        ]
        for (name, codec, fmt, extra) in cases {
            let url = tmp.appendingPathComponent("evs-probe-\(name).mov")
            lines.append("encode \(name): \(probeEncode(codec: codec, pixelFormat: fmt, url: url, extra: extra))")
        }
        return lines
    }

    static func probePixelBuffer(device: MTLDevice, format: OSType, lumaFormat: MTLPixelFormat, chromaFormat: MTLPixelFormat) -> String {
        var cacheOut: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cacheOut) == kCVReturnSuccess,
              let cache = cacheOut else { return "cache FAILED" }
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pbOut: CVPixelBuffer?
        let rc = CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, format, attrs as CFDictionary, &pbOut)
        guard rc == kCVReturnSuccess, let pb = pbOut else { return "buffer FAILED \(rc)" }
        let usage = MTLTextureUsage([.shaderRead, .renderTarget]).rawValue
        let texAttrs = [kCVMetalTextureUsage as String: usage] as CFDictionary
        var out: [String] = []
        for (plane, fmt) in [(0, lumaFormat), (1, chromaFormat)] {
            let w = CVPixelBufferGetWidthOfPlane(pb, plane)
            let h = CVPixelBufferGetHeightOfPlane(pb, plane)
            var cvTex: CVMetalTexture?
            let r = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, texAttrs, fmt, w, h, plane, &cvTex)
            if r == kCVReturnSuccess, let t = cvTex, let tex = CVMetalTextureGetTexture(t) {
                out.append("plane\(plane)=\(w)x\(h) usage=\(tex.usage.rawValue)")
            } else {
                out.append("plane\(plane) FAILED \(r)")
            }
        }
        return out.joined(separator: " ")
    }

    static func probeEncode(codec: AVVideoCodecType, pixelFormat: OSType, url: URL, extra: [String: Any]) -> String {
        try? FileManager.default.removeItem(at: url)
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            var settings: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: 256,
                AVVideoHeightKey: 144,
            ]
            for (k, v) in extra { settings[k] = v }
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
                return "settings not accepted"
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                    kCVPixelBufferWidthKey as String: 256,
                    kCVPixelBufferHeightKey as String: 144,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ])
            guard writer.canAdd(input) else { return "cannot add input" }
            writer.add(input)
            guard writer.startWriting() else {
                return "startWriting FAILED \(String(describing: writer.error))"
            }
            writer.startSession(atSourceTime: .zero)
            for i in 0..<5 {
                var waited = 0
                while !input.isReadyForMoreMediaData && waited < 5000 {
                    usleep(2000)
                    waited += 1
                }
                guard let pool = adaptor.pixelBufferPool else { return "no pixel buffer pool" }
                var pbOut: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut)
                guard let pb = pbOut else { return "pool gave no buffer" }
                if !adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)) {
                    return "append FAILED \(String(describing: writer.error))"
                }
            }
            input.markAsFinished()
            let sem = DispatchSemaphore(value: 0)
            writer.finishWriting { sem.signal() }
            sem.wait()
            if writer.status == .completed {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
                return "ok (\(size ?? -1) bytes)"
            }
            return "FAILED \(String(describing: writer.error))"
        } catch {
            return "ERROR \(error)"
        }
    }
}
