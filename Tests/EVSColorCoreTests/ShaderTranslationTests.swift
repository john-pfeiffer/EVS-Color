import XCTest
@testable import EVSColorCore

/// The Direct3D shaders are made from the Metal source. Whether they compile and give
/// the right picture is tested on Windows; here, that nothing of Metal is left in them.
final class ShaderTranslationTests: XCTestCase {
    func testEveryPassIsTranslated() {
        let names = Shaders.hlslPasses.map(\.name)
        XCTAssertEqual(names, [
            "evs_main_fragment", "evs_down_fragment", "evs_bright_fragment", "evs_glow_fragment",
            "evs_luma_fragment", "evs_chroma_fragment", "evs_smear_fragment", "evs_keep_fragment",
            "evs_echo_fragment", "evs_light_fragment", "evs_glitch_fragment",
        ])
        // As many as the Metal source has.
        let metal = Shaders.source
        XCTAssertEqual(names.count, metal.components(separatedBy: "\nfragment float4 ").count - 1)
    }

    func testNothingOfMetalIsLeft() {
        for pass in Shaders.hlslPasses {
            let code = HLSLTranslator.withoutComments(pass.source)
            for word in ["[[", "]]", "constant ", "thread ", "texture2d", "texture3d", ".sample(", ".read(", " level(",
                         "mix(", "fract(", "metal", "fragment float4", "vertex ", "VOut", "in.pos", ".get_width", "&u", "static float"] {
                XCTAssertFalse(code.contains(word), "\(pass.name) still has \(word)")
            }
            // The uniforms are only ever read as a global.
            let bare = HLSLTranslator.replace(code, #"\bu\."#, "")
            XCTAssertNil(bare.range(of: #"\bu\b(?!;)"#, options: .regularExpression), "\(pass.name) hands the uniforms on")
            // No vector is made from a single value.
            for type in ["float", "int", "uint"] {
                for n in 2...4 {
                    var rest = code.startIndex
                    while let call = code.range(of: "\(type)\(n)(", range: rest..<code.endIndex) {
                        let open = code.index(before: call.upperBound)
                        let before = code[code.index(before: call.lowerBound)]
                        if let close = HLSLTranslator.matching(code, open), !(before.isLetter || before.isNumber || before == "_") {
                            let count = HLSLTranslator.arguments(String(code[code.index(after: open)..<close])).count
                            XCTAssertGreaterThan(count, 1, "\(pass.name): \(code[call.lowerBound...close])")
                        }
                        rest = call.upperBound
                    }
                }
            }
            // Braces and parentheses still pair up.
            XCTAssertEqual(code.filter { $0 == "{" }.count, code.filter { $0 == "}" }.count, pass.name)
            XCTAssertEqual(code.filter { $0 == "(" }.count, code.filter { $0 == ")" }.count, pass.name)
            XCTAssertTrue(code.contains("float4 \(pass.name)(float4 evs_pos : SV_Position) : SV_Target"), pass.name)
        }
    }

    func testThePassesKnowWhatTheyRead() throws {
        let main = try XCTUnwrap(Shaders.hlslPass("evs_main_fragment"))
        XCTAssertEqual(main.textures.map(\.name), ["texA", "texB", "techLUT", "lookLUT", "smallTex", "glowTex", "lensTable", "prepared", "hazeTex"])
        XCTAssertEqual(main.textures.map(\.slot), [0, 1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(main.textures.map(\.dimensions), [2, 2, 3, 3, 2, 2, 2, 2, 2])
        XCTAssertTrue(main.usesSampler)
        XCTAssertTrue(main.usesMarks)
        XCTAssertTrue(main.source.contains("Texture3D<float4> techLUT : register(t2);"))
        XCTAssertTrue(main.source.contains("Buffer<float4> marks : register(t13);"))
        XCTAssertTrue(main.source.contains("SamplerState lin : register(s0);"))

        let luma = try XCTUnwrap(Shaders.hlslPass("evs_luma_fragment"))
        XCTAssertEqual(luma.textures, [HLSLTexture(name: "rgbTex", slot: 0, dimensions: 2)])
        XCTAssertFalse(luma.usesSampler)
        XCTAssertFalse(luma.usesMarks)

        let echo = try XCTUnwrap(Shaders.hlslPass("evs_echo_fragment"))
        XCTAssertEqual(echo.textures.map(\.slot).max(), 12)
        XCTAssertLessThan(12, Shaders.hlslMarksSlot)
    }

    func testTheRewritingRules() {
        let t = HLSLTranslator.rewritten
        XCTAssertEqual(t("float3 c = mix(a, b, fract(x));"), "float3 c = lerp(a, b, frac(x));")
        XCTAssertEqual(t("static float3 f(float3 c, constant Uniforms &u) {"), "float3 f(float3 c) {")
        XCTAssertEqual(t("static float2 f(constant Uniforms &u) {"), "float2 f() {")
        XCTAssertEqual(t("c = evs_grade(src, seen, u, techLUT, lookLUT) + f(u) + g(u, 1.0) + u.gain.x;"),
                       "c = evs_grade(src, seen, techLUT, lookLUT) + f() + g(1.0) + u.gain.x;")
        XCTAssertEqual(t("return tex.sample(s, uv + float2(o.x, 0.0), level(max(lod, 0.0))).rgb;"),
                       "return tex.SampleLevel(s, uv + float2(o.x, 0.0), max(lod, 0.0)).rgb;")
        XCTAssertEqual(t("float3 a = lut.read(i + uint3(1, 0, 0)).rgb;"), "float3 a = evs_read(lut, i + uint3(1, 0, 0)).rgb;")
        XCTAssertEqual(t("return select(lo, hi, v >= float3(cut2));"), "return evs_select(lo, hi, v >= ((float3)(cut2)));")
        XCTAssertEqual(t("float2 p = min(abs(d) * 2.0, float2(1.0)) * float2(n, max(a, b));"),
                       "float2 p = min(abs(d) * 2.0, ((float2)(1.0))) * float2(n, max(a, b));")
        XCTAssertEqual(t("float3 x = float3(dot(a, float3(b))) + float3(0.0, 1.0, float2(k).x);"),
                       "float3 x = ((float3)(dot(a, ((float3)(b))))) + float3(0.0, 1.0, ((float2)(k)).x);")
        XCTAssertEqual(t("static float2 f(texture2d<float> table, sampler s, thread float2 &footprint) {"),
                       "float2 f(Texture2D<float4> table, SamplerState s, inout float2 footprint) {")
        XCTAssertEqual(t("static float3 f(float3 c, constant float4 *marks, constant Uniforms &u) {"), "float3 f(float3 c, Buffer<float4> marks) {")
        XCTAssertEqual(t("    constant float3 EVS_LUMA = float3(0.2126, 0.7152, 0.0722);"), "    static const float3 EVS_LUMA = float3(0.2126, 0.7152, 0.0722);")
        XCTAssertEqual(t("int w = int(rgbTex.get_width());"), "int w = int(evs_width(rgbTex));")
        XCTAssertEqual(t("uint3 i = uint3(base); int2 p = int2(q.xy) * 2 + int2(x, y);"), "uint3 i = ((uint3)(base)); int2 p = ((int2)(q.xy)) * 2 + int2(x, y);")
        XCTAssertEqual(t("return saturate(float3(l) + (c - float3(l)) * t);"), "return saturate(((float3)(l)) + (c - ((float3)(l))) * t);")
        XCTAssertEqual(t("x = max(float2(a), float2(float2(b).x, 1.0));"), "x = max(((float2)(a)), float2(((float2)(b)).x, 1.0));")
    }

    func testTheUniformBlockHasNoNameHLSLKeepsForItself() {
        let kept: Set<String> = ["line", "point", "linear", "sample", "pass", "texture", "half", "matrix", "vector", "string", "shared",
                                 "precise", "triangle", "in", "out", "inout", "register", "uniform", "static", "const", "float", "int", "bool"]
        for slot in UniformSlot.allCases {
            XCTAssertFalse(kept.contains("\(slot)"), "\(slot)")
        }
    }
}
