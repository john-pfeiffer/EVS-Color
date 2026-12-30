import Foundation

/// A texture a pass reads, and the register it is bound to.
public struct HLSLTexture: Equatable {
    public var name: String
    public var slot: Int
    /// 2 for a picture, 3 for a LUT.
    public var dimensions: Int
}

/// One pass of the renderer as HLSL for Direct3D 11: a pixel shader of its own.
public struct HLSLPass {
    /// The name of the pass, which is also the entry point: `evs_main_fragment`.
    public var name: String
    /// The complete source.
    public var source: String
    public var textures: [HLSLTexture]
    public var usesSampler: Bool
    /// The pass reads the list of film marks and light leaks, a buffer of float4 at
    /// `Shaders.hlslMarksSlot`.
    public var usesMarks: Bool
}

/// The shaders for Direct3D, made from the Metal source.
///
/// The two languages are close relatives, and the Metal source keeps to what both
/// have. What differs is rewritten here: how textures are declared and read, a few
/// names (`mix` is `lerp`), and the entry points, each of which becomes a pixel shader
/// of its own with its textures as globals. Nothing is translated by hand, so a change
/// to a shader reaches both.
extension Shaders {
    /// The register of the buffer of film marks and light leaks.
    public static let hlslMarksSlot = 13

    /// The vertex shader every pass uses: one oversized triangle over the whole target.
    public static let hlslVertex = """
    float4 evs_vertex(uint vid : SV_VertexID) : SV_Position {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        return float4(p * 2.0 - 1.0, 0.0, 1.0);
    }

    """

    public static let hlslPasses: [HLSLPass] = HLSLTranslator.passes(from: functions)

    public static func hlslPass(_ name: String) -> HLSLPass? {
        hlslPasses.first { $0.name == name }
    }
}

enum HLSLTranslator {
    /// What the translated source relies on.
    static var prelude: String {
        """
        // Made from the Metal source of EVS Color. Not to be edited.

        float2 evs_select(float2 a, float2 b, bool2 c) { return float2(c.x ? b.x : a.x, c.y ? b.y : a.y); }
        float3 evs_select(float3 a, float3 b, bool3 c) { return float3(c.x ? b.x : a.x, c.y ? b.y : a.y, c.z ? b.z : a.z); }

        float4 evs_read(Texture2D<float4> t, uint2 i) { return t.Load(int3(i, 0)); }
        float4 evs_read(Texture3D<float4> t, uint3 i) { return t.Load(int4(i, 0)); }
        uint evs_width(Texture2D<float4> t) { uint w; uint h; t.GetDimensions(w, h); return w; }
        uint evs_height(Texture2D<float4> t) { uint w; uint h; t.GetDimensions(w, h); return h; }

        \(GradeUniforms.metalStructSource)
        cbuffer EVSUniforms : register(b0) {
            Uniforms u;
        };

        """
    }

    static func passes(from metal: String) -> [HLSLPass] {
        var helpers = ""
        var entries: [(name: String, textures: [HLSLTexture], sampler: String?, marks: String?, body: String)] = []
        for item in items(of: metal) {
            let code = withoutComments(item).trimmingCharacters(in: .whitespacesAndNewlines)
            if code.isEmpty || code.hasPrefix("vertex ") || code.hasPrefix("struct VOut") {
                continue
            }
            if code.hasPrefix("fragment ") {
                entries.append(entry(item))
            } else {
                helpers += rewritten(item)
            }
        }
        return entries.map { e in
            var source = prelude + helpers + "\n"
            for t in e.textures {
                source += "Texture\(t.dimensions)D<float4> \(t.name) : register(t\(t.slot));\n"
            }
            if let marks = e.marks {
                source += "Buffer<float4> \(marks) : register(t\(Shaders.hlslMarksSlot));\n"
            }
            if let sampler = e.sampler {
                source += "SamplerState \(sampler) : register(s0);\n"
            }
            source += "\nfloat4 \(e.name)(float4 evs_pos : SV_Position) : SV_Target " + e.body + "\n"
            return HLSLPass(name: e.name, source: source, textures: e.textures, usesSampler: e.sampler != nil, usesMarks: e.marks != nil)
        }
    }

    // MARK: - Taking the source apart

    /// The declarations of the source, one by one: each function, struct or constant,
    /// with the comment above it.
    static func items(of source: String) -> [String] {
        var out: [String] = []
        var current = ""
        var braces = 0, parens = 0
        var inComment = false
        var justClosed = false
        var previous: Character = " "
        for ch in source {
            current.append(ch)
            if inComment {
                if ch == "\n" { inComment = false }
            } else if ch == "/" && previous == "/" {
                inComment = true
            } else if ch == "{" {
                braces += 1
            } else if ch == "}" {
                braces -= 1
                justClosed = braces == 0
            } else if ch == "(" {
                parens += 1
            } else if ch == ")" {
                parens -= 1
            } else if braces == 0 && parens == 0 {
                if ch == ";" {
                    // The end of a constant, or the one after a struct.
                    out.append(current)
                    current = ""
                    justClosed = false
                } else if justClosed && !ch.isWhitespace {
                    // A function ended, and the next declaration has begun.
                    current.removeLast()
                    out.append(current)
                    current = String(ch)
                    justClosed = false
                }
            }
            previous = ch
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(current)
        }
        return out
    }

    static func withoutComments(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let range = line.range(of: "//") else { return String(line) }
            return String(line[line.startIndex..<range.lowerBound])
        }.joined(separator: "\n")
    }

    /// One fragment function: its name, what it is given, and its body as HLSL.
    static func entry(_ item: String) -> (name: String, textures: [HLSLTexture], sampler: String?, marks: String?, body: String) {
        guard let start = item.range(of: "fragment float4 "),
              let open = item[start.upperBound...].firstIndex(of: "("),
              let close = matching(item, open),
              let brace = item[close...].firstIndex(of: "{") else {
            preconditionFailure("not a fragment function: \(item.prefix(80))")
        }
        let name = item[start.upperBound..<open].trimmingCharacters(in: .whitespaces)
        var textures: [HLSLTexture] = []
        var sampler: String?
        var marks: String?
        for raw in arguments(String(item[item.index(after: open)..<close])) {
            let words = raw.replacingOccurrences(of: "[[", with: " [[").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            guard let attribute = words.last, words.count >= 3 else {
                preconditionFailure("\(name): unknown parameter \(raw)")
            }
            let parameter = words[words.count - 2].trimmingCharacters(in: CharacterSet(charactersIn: "&*"))
            func number() -> Int {
                Int(attribute.filter(\.isNumber)) ?? -1
            }
            if attribute == "[[stage_in]]" || attribute == "[[buffer(0)]]" {
                continue
            } else if attribute.hasPrefix("[[texture("), words[0] == "texture2d<float>" || words[0] == "texture3d<float>" {
                textures.append(HLSLTexture(name: parameter, slot: number(), dimensions: words[0] == "texture3d<float>" ? 3 : 2))
            } else if attribute.hasPrefix("[[sampler(") {
                sampler = parameter
            } else if attribute == "[[buffer(1)]]" {
                marks = parameter
            } else {
                preconditionFailure("\(name): unknown parameter \(raw)")
            }
        }
        let body = rewritten(String(item[brace...])).replacingOccurrences(of: "in.pos", with: "evs_pos")
        return (name, textures, sampler, marks, body)
    }

    // MARK: - Rewriting

    /// Metal source as HLSL: for everything but the signature of an entry point.
    static func rewritten(_ metal: String) -> String {
        var s = metal
        // Functions need no storage class; constants are `static const`.
        s = replace(s, #"(?m)^(\s*)static\s+"#, "$1")
        s = replace(s, #"(?m)^(\s*)constant\s+(float[234]?)\s+(\w+)\s*="#, "$1static const $2 $3 =")
        // The uniforms are a global, not something handed from function to function.
        s = replace(s, #",\s*constant\s+Uniforms\s*&\s*u\b"#, "")
        s = replace(s, #"\(\s*constant\s+Uniforms\s*&\s*u\s*,\s*"#, "(")
        s = replace(s, #"\(\s*constant\s+Uniforms\s*&\s*u\s*\)"#, "()")
        s = replace(s, #",\s*u\s*(?=[,)])"#, "")
        s = replace(s, #"\(\s*u\s*,\s*"#, "(")
        s = replace(s, #"\(\s*u\s*\)"#, "()")
        // Parameters.
        s = replace(s, #"constant\s+float4\s*\*\s*(\w+)"#, "Buffer<float4> $1")
        s = replace(s, #"thread\s+(\w+)\s*&\s*(\w+)"#, "inout $1 $2")
        s = s.replacingOccurrences(of: "texture2d<float>", with: "Texture2D<float4>")
        s = s.replacingOccurrences(of: "texture3d<float>", with: "Texture3D<float4>")
        s = replace(s, #"\bsampler\b"#, "SamplerState")
        // Reading textures.
        s = sampling(s)
        s = replace(s, #"(\w+)\.read\("#, "evs_read($1, ")
        s = replace(s, #"(\w+)\.get_width\(\)"#, "evs_width($1)")
        s = replace(s, #"(\w+)\.get_height\(\)"#, "evs_height($1)")
        // Names.
        s = replace(s, #"\bmix\("#, "lerp(")
        s = replace(s, #"\bfract\("#, "frac(")
        s = replace(s, #"\bselect\("#, "evs_select(")
        // A vector made from one value is a cast.
        for type in ["float", "int", "uint"] {
            for n in 2...4 {
                s = singleArgument(s, "\(type)\(n)")
            }
        }
        return s
    }

    static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { preconditionFailure("bad pattern \(pattern)") }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// The index of the parenthesis that closes the one at `open`.
    static func matching(_ text: String, _ open: String.Index) -> String.Index? {
        var depth = 0
        var i = open
        while i < text.endIndex {
            if text[i] == "(" {
                depth += 1
            } else if text[i] == ")" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// What is between a pair of parentheses, split at the commas that are its own.
    static func arguments(_ inside: String) -> [String] {
        var out: [String] = []
        var current = ""
        var depth = 0
        for ch in inside {
            if ch == "(" || ch == "[" { depth += 1 }
            if ch == ")" || ch == "]" { depth -= 1 }
            if ch == "," && depth == 0 {
                out.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(ch)
            }
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { out.append(last) }
        return out
    }

    /// `t.sample(s, uv, level(l))` becomes `t.SampleLevel(s, uv, l)`.
    static func sampling(_ text: String) -> String {
        var s = text
        var from = s.startIndex
        while let call = s.range(of: ".sample(", range: from..<s.endIndex) {
            let open = s.index(before: call.upperBound)
            guard let close = matching(s, open) else { preconditionFailure("unbalanced sample call") }
            let parts = arguments(String(s[s.index(after: open)..<close]))
            guard parts.count == 3, parts[2].hasPrefix("level("), parts[2].hasSuffix(")") else {
                preconditionFailure("a sample call without a level: \(s[call.lowerBound..<close])")
            }
            let level = parts[2].dropFirst(6).dropLast()
            let replacement = ".SampleLevel(\(parts[0]), \(parts[1]), \(level))"
            let offset = s.distance(from: s.startIndex, to: call.lowerBound)
            s.replaceSubrange(call.lowerBound...close, with: replacement)
            // On to what is inside, which may sample as well.
            from = s.index(s.startIndex, offsetBy: offset + 1)
        }
        return s
    }

    /// `float3(x)` with a single value becomes `((float3)(x))`: HLSL has no such
    /// constructor, but a cast does the same, for one number and for a vector alike.
    static func singleArgument(_ text: String, _ type: String) -> String {
        var s = text
        var from = s.startIndex
        while let call = s.range(of: type + "(", range: from..<s.endIndex) {
            let offset = s.distance(from: s.startIndex, to: call.lowerBound)
            let before = call.lowerBound > s.startIndex ? s[s.index(before: call.lowerBound)] : " "
            let open = s.index(before: call.upperBound)
            var step = 1
            if !(before.isLetter || before.isNumber || before == "_" || before == "("), let close = matching(s, open),
               arguments(String(s[s.index(after: open)..<close])).count == 1 {
                s.insert(")", at: close)
                s.replaceSubrange(call.lowerBound..<open, with: "((\(type))")
                step = type.count + 4
            }
            from = s.index(s.startIndex, offsetBy: offset + step)
        }
        return s
    }
}
