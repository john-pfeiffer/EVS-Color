import Foundation

/// Shader source for every pass, written in Metal Shading Language and compiled at
/// start-up. On Windows the same source is turned into HLSL (`Shaders.hlsl`), so there
/// is one set of shaders, not two.
///
/// `evs_grade` is the GPU twin of `ReferencePipeline.grade`: same steps, same names,
/// same constants. The uniform block is generated from `UniformSlot`, so the two sides
/// cannot drift apart in layout.
public enum Shaders {
    /// The Metal source of all passes.
    public static var source: String {
        header + GradeUniforms.metalStructSource + functions
    }

    /// Everything after the uniform block, in the order it has to be declared.
    static var functions: String {
        body + EffectShaders.helpers + StyleShaders.helpers + passes + EffectShaders.passes + StyleShaders.passes
    }

    static let header = #"""
    #include <metal_stdlib>
    using namespace metal;

    """#

    static let body = #"""

    constant float3 EVS_LUMA = float3(0.2126, 0.7152, 0.0722);
    constant float EVS_LN10 = 2.302585092994046;

    struct VOut {
        float4 pos [[position]];
    };

    // One oversized triangle covering the whole target.
    vertex VOut evs_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    // ---------------------------------------------------------------- transfer curves

    static float3 evs_fuji_decode(float3 v, float a, float b, float c, float d, float e, float f, float cut2) {
        float3 hi = (exp((v - d) / c * EVS_LN10) - b) / a;
        float3 lo = (v - f) / e;
        return select(lo, hi, v >= float3(cut2));
    }

    static float3 evs_fuji_encode(float3 x, float a, float b, float c, float d, float e, float f, float cut1) {
        float3 hi = c * (log(max(a * x + b, 1e-10)) / EVS_LN10) + d;
        float3 lo = e * x + f;
        return select(lo, hi, x >= float3(cut1));
    }

    static float3 evs_decode(float3 v, int profile) {
        if (profile == 1) {
            return evs_fuji_decode(v, 0.555556, 0.009468, 0.344676, 0.790453, 8.735631, 0.092864, 0.100537775223865);
        }
        if (profile == 2) {
            return evs_fuji_decode(v, 5.555556, 0.064829, 0.245281, 0.384316, 8.799461, 0.092864, 0.100686685370811);
        }
        if (profile == 3) {
            return (exp(v * 5.991464547107982) - 1.0) / 399.0;
        }
        if (profile == 4) {
            return (exp(v * 4.727387818712341) - 1.0) / 112.0;
        }
        if (profile == 5) {
            return v;
        }
        return sign(v) * pow(abs(v), float3(2.2));
    }

    static float3 evs_encode(float3 x, int profile) {
        if (profile == 1) {
            return evs_fuji_encode(x, 0.555556, 0.009468, 0.344676, 0.790453, 8.735631, 0.092864, 0.00089);
        }
        if (profile == 2) {
            return evs_fuji_encode(x, 5.555556, 0.064829, 0.245281, 0.384316, 8.799461, 0.092864, 0.000889);
        }
        if (profile == 3) {
            return log(max(x, 0.0) * 399.0 + 1.0) / 5.991464547107982;
        }
        if (profile == 4) {
            return log(max(x, 0.0) * 112.0 + 1.0) / 4.727387818712341;
        }
        if (profile == 5) {
            return x;
        }
        return sign(x) * pow(abs(x), float3(1.0 / 2.2));
    }

    // ---------------------------------------------------------------- conversion

    static float3 evs_rolloff(float3 x, float whitePoint) {
        const float k = 0.5;
        if (whitePoint <= 1.0001) {
            return x;
        }
        float3 t = max((x - k) / (1.0 - k), 0.0);
        float3 f = t * (1.0 + t / (whitePoint * whitePoint)) / (1.0 + t);
        return select(k + (1.0 - k) * f, x, x <= float3(k));
    }

    static float evs_filmic_curve(float x, float4 tone) {
        float p = pow(max(x, 0.0), tone.x);
        return tone.z * p / (p + tone.y);
    }

    static float3 evs_filmic(float3 lin, float4 tone) {
        float y = dot(lin, EVS_LUMA);
        float mn = min(lin.x, min(lin.y, lin.z));
        if (mn < 0.0) {
            if (y <= 0.0) {
                lin = float3(0.0);
            } else {
                lin = float3(y) + (lin - float3(y)) * (y / (y - mn));
            }
        }
        float3 perChannel = float3(evs_filmic_curve(lin.x, tone), evs_filmic_curve(lin.y, tone), evs_filmic_curve(lin.z, tone));
        float peak = max(lin.x, max(lin.y, lin.z));
        float3 scaled = float3(0.0);
        if (peak > 1e-6) {
            scaled = lin * (evs_filmic_curve(peak, tone) / peak);
        }
        float3 o = mix(perChannel, scaled, tone.w);
        return pow(saturate(o), float3(1.0 / 2.4));
    }

    // Tetrahedral interpolation into a 3D LUT.
    static float3 evs_lut(texture3d<float> lut, float size, float3 domMin, float3 domScale, float3 color) {
        float n = size - 1.0;
        float3 p = saturate((color - domMin) * domScale) * n;
        float3 base = min(floor(p), float3(n - 1.0));
        float3 f = p - base;
        uint3 i = uint3(base);
        float3 c000 = lut.read(i).rgb;
        float3 c111 = lut.read(i + uint3(1, 1, 1)).rgb;
        if (f.x > f.y) {
            if (f.y > f.z) {
                float3 c100 = lut.read(i + uint3(1, 0, 0)).rgb;
                float3 c110 = lut.read(i + uint3(1, 1, 0)).rgb;
                return c000 + (c100 - c000) * f.x + (c110 - c100) * f.y + (c111 - c110) * f.z;
            } else if (f.x > f.z) {
                float3 c100 = lut.read(i + uint3(1, 0, 0)).rgb;
                float3 c101 = lut.read(i + uint3(1, 0, 1)).rgb;
                return c000 + (c100 - c000) * f.x + (c101 - c100) * f.z + (c111 - c101) * f.y;
            } else {
                float3 c001 = lut.read(i + uint3(0, 0, 1)).rgb;
                float3 c101 = lut.read(i + uint3(1, 0, 1)).rgb;
                return c000 + (c001 - c000) * f.z + (c101 - c001) * f.x + (c111 - c101) * f.y;
            }
        } else {
            if (f.z > f.y) {
                float3 c001 = lut.read(i + uint3(0, 0, 1)).rgb;
                float3 c011 = lut.read(i + uint3(0, 1, 1)).rgb;
                return c000 + (c001 - c000) * f.z + (c011 - c001) * f.y + (c111 - c011) * f.x;
            } else if (f.z > f.x) {
                float3 c010 = lut.read(i + uint3(0, 1, 0)).rgb;
                float3 c011 = lut.read(i + uint3(0, 1, 1)).rgb;
                return c000 + (c010 - c000) * f.y + (c011 - c010) * f.z + (c111 - c011) * f.x;
            } else {
                float3 c010 = lut.read(i + uint3(0, 1, 0)).rgb;
                float3 c110 = lut.read(i + uint3(1, 1, 0)).rgb;
                return c000 + (c010 - c000) * f.y + (c110 - c010) * f.x + (c111 - c110) * f.z;
            }
        }
    }

    // ---------------------------------------------------------------- display-referred grade

    static float3 evs_scurve(float3 x, float k) {
        const float p = 0.435;
        float3 lo = p * pow(max(x / p, 0.0), float3(k));
        float3 hi = 1.0 - (1.0 - p) * pow(max((1.0 - x) / (1.0 - p), 0.0), float3(k));
        return select(hi, lo, x < float3(p));
    }

    static float3 evs_primaries(float3 c, constant Uniforms &u) {
        float4 a = u.basicA;
        float4 b = u.basicB;

        // Blacks and whites: weighted towards their end of the range.
        float3 inv = 1.0 - c;
        c += (inv * inv) * (inv * inv) * a.y;
        c = saturate(c);
        c += (c * c) * (c * c) * a.z;
        c = saturate(c);

        // Contrast around mid grey.
        c = evs_scurve(c, a.x);

        // Shadows scale the distance from black, highlights the distance from white.
        float l = dot(c, EVS_LUMA);
        float gs = exp2(a.w * (1.0 - smoothstep(0.0, 0.55, l)));
        float gh = exp2(-b.x * smoothstep(0.45, 1.0, l));
        c *= gs;
        c = 1.0 - (1.0 - c) * gh;
        c = saturate(c);

        // Colour wheels: lift / gamma / gain.
        c = pow(max(u.gain.xyz * (c + u.lift.xyz * (1.0 - c)), 0.0), u.invGamma.xyz);

        // Saturation and vibrance.
        float l2 = dot(c, EVS_LUMA);
        float spread = max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z));
        float factor = b.y * (1.0 + b.z * (1.0 - saturate(spread)));
        c = float3(l2) + (c - float3(l2)) * factor;
        return saturate(c);
    }

    // ---------------------------------------------------------------- colour mixer
    //
    // The twin of `ColorMixer.apply`.

    // Hue in sixths of the circle: 0 red, 1 yellow, 2 green, 3 aqua, 4 blue, 5 magenta.
    static float evs_hue(float3 c, float mx, float chroma) {
        float h;
        if (c.r >= mx) {
            h = (c.g - c.b) / chroma;
        } else if (c.g >= mx) {
            h = 2.0 + (c.b - c.r) / chroma;
        } else {
            h = 4.0 + (c.r - c.g) / chroma;
        }
        return h < 0.0 ? h + 6.0 : h;
    }

    // Back into range by taking colour out, which keeps the hue and the brightness l.
    static float3 evs_fit(float3 c, float l) {
        float mx = max(c.r, max(c.g, c.b));
        float mn = min(c.r, min(c.g, c.b));
        float t = 1.0;
        if (mx > 1.0) {
            t = min(t, (1.0 - l) / (mx - l));
        }
        if (mn < 0.0) {
            t = min(t, l / (l - mn));
        }
        return saturate(float3(l) + (c - float3(l)) * t);
    }

    static float3 evs_mixer(float3 c, constant Uniforms &u) {
        float mx = max(c.r, max(c.g, c.b));
        float mn = min(c.r, min(c.g, c.b));
        float chroma = mx - mn;
        // Grey has no hue to go by.
        if (chroma < 1e-4) {
            return c;
        }
        float h = evs_hue(c, mx, chroma);
        float t = h * 2.0;
        float cell = floor(t);
        int i = int(cell) % 12;
        float4 m = mix(u.mixer[i], u.mixer[(i + 1) % 12], t - cell);
        float l = dot(c, EVS_LUMA);

        // Hue: turned around the grey axis, and as bright as it was.
        if (m.x != 0.0) {
            float3 full = saturate(abs(fract((h + m.x) / 6.0 + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0);
            float3 turned = float3(mn) + full * chroma;
            float lt = dot(turned, EVS_LUMA);
            c = evs_fit(turned * (l / max(lt, 1e-4)), l);
        }

        // Saturation.
        c = evs_fit(float3(l) + (c - float3(l)) * m.y, l);

        // Brightness, for as far as the pixel has the colour at all.
        float stops = m.z * smoothstep(0.0, 0.3, chroma / (mx + 0.1));
        float gain = exp2(stops);
        if (gain > 1.0) {
            // Brighter as the colour it is, as far as that goes, and paler from there.
            float top = max(c.r, max(c.g, c.b));
            float fits = min(gain, 1.0 / max(top, 1e-3));
            c = 1.0 - (1.0 - c * fits) * (fits / gain);
        } else {
            c *= gain;
        }
        return saturate(c);
    }

    static float evs_mask_coverage(MaskU m, float aspect, float2 uv, float3 c) {
        float2 p = float2((uv.x - m.m0.x) * aspect, uv.y - m.m0.y);
        float2 q = float2(p.x * m.m0.z + p.y * m.m0.w, -p.x * m.m0.w + p.y * m.m0.z);
        float w = 1.0;
        int type = int(m.m1.w + 0.5);
        if (type == 1) {
            float d = length(q * m.m1.xy);
            w = 1.0 - smoothstep(1.0 - m.m1.z, 1.0, d);
        } else if (type == 2) {
            w = 1.0 - smoothstep(-0.5, 0.5, q.y * m.m1.x);
        }
        if (m.m3.x > 0.5) {
            w = 1.0 - w;
        }
        if (m.m2.w > 0.5) {
            float l = dot(c, EVS_LUMA);
            w *= smoothstep(m.m2.x - m.m2.z, m.m2.x, l) * (1.0 - smoothstep(m.m2.y, m.m2.y + m.m2.z, l));
        }
        return w;
    }

    struct GradeResult {
        float3 color;
        float overlay;
    };

    // src: the pixel as the camera encoded it. uv: position, (0,0) top-left.
    static GradeResult evs_grade(float3 src, float2 uv, constant Uniforms &u,
                                 texture3d<float> techLUT, texture3d<float> lookLUT) {
        int profile = int(u.inputA.x + 0.5);
        int mode = int(u.inputA.y + 0.5);

        // 1. Camera encoding -> linear light.
        float3 lin = evs_decode(src, profile);

        // 2. Exposure, white balance and (for the built-in conversion) gamut.
        lin = u.preM0.xyz * lin.x + u.preM1.xyz * lin.y + u.preM2.xyz * lin.z;

        // 3. Conversion to display-referred Rec.709.
        float3 c;
        if (mode == 1) {
            c = evs_filmic(lin, u.toneA);
        } else if (mode == 2) {
            c = evs_encode(lin, profile);
        } else if (mode == 3) {
            c = log2(max(lin, 0.0) * \#(LogCurves.shaperGain) + 1.0) / 16.0;
        } else {
            c = evs_encode(evs_rolloff(lin, u.inputA.z), 0);
        }
        if (u.inputA.w > 0.5) {
            c = evs_lut(techLUT, u.lutA.x, u.techDomMin.xyz, u.techDomScale.xyz, c);
        }
        c = saturate(c);

        // 4. Contrast, tone, wheels, saturation.
        c = evs_primaries(c, u);

        // 4b. One colour at a time.
        if (u.lutA.w > 0.5) {
            c = evs_mixer(c, u);
        }

        // 5. Local adjustments.
        GradeResult r;
        r.overlay = 0.0;
        int count = int(u.basicB.w + 0.5);
        int overlayIndex = int(floor(u.frameA.w + 0.5));
        for (int i = 0; i < count; i++) {
            MaskU m = u.masks[i];
            float coverage = evs_mask_coverage(m, u.frameA.x, uv, c);
            if (i == overlayIndex) {
                r.overlay = coverage;
            }
            float3 a = saturate(c * m.m4.xyz);
            a = evs_scurve(a, m.m3.z);
            float la = dot(a, EVS_LUMA);
            a = saturate(float3(la) + (a - float3(la)) * m.m3.w);
            c = mix(c, a, coverage * m.m3.y);
        }

        // 6. Creative look.
        if (u.lutA.y > 1.5 && u.lutA.z > 0.0) {
            float3 looked = saturate(evs_lut(lookLUT, u.lutA.y, u.lookDomMin.xyz, u.lookDomScale.xyz, c));
            c = mix(c, looked, u.lutA.z);
        }
        r.color = c;
        return r;
    }

    // ---------------------------------------------------------------- source sampling

    // Display uv -> stored-frame uv for footage carrying a rotation flag.
    static float2 evs_orient(float2 uv, int quarterTurns) {
        if (quarterTurns == 1) {
            return float2(uv.y, 1.0 - uv.x);
        }
        if (quarterTurns == 2) {
            return float2(1.0 - uv.x, 1.0 - uv.y);
        }
        if (quarterTurns == 3) {
            return float2(1.0 - uv.y, uv.x);
        }
        return uv;
    }

    // Where a point of the straightened picture was recorded, both in stored-frame uv: the
    // twin of `LensMap.source`. The table holds one quadrant of the picture, and is read
    // by hand because a sampler's own weights are too coarse for positions. The footprint
    // is scaled by how much the lens squeezes or spreads the picture here.
    static float2 evs_lens(texture2d<float> table, float size, float2 uv, thread float2 &footprint) {
        float n = size - 1.0;
        float2 d = uv - 0.5;
        float2 p = min(abs(d) * 2.0, float2(1.0)) * n;
        float2 base = min(floor(p), float2(n - 1.0));
        float2 f = p - base;
        uint2 i = uint2(base);
        float2 c00 = table.read(i).rg;
        float2 c10 = table.read(i + uint2(1, 0)).rg;
        float2 c01 = table.read(i + uint2(0, 1)).rg;
        float2 c11 = table.read(i + uint2(1, 1)).rg;
        float2 across = mix(c10 - c00, c11 - c01, f.y);
        float2 down = mix(c01 - c00, c11 - c10, f.x);
        footprint = 2.0 * n * (abs(across) * footprint.x + abs(down) * footprint.y);
        float2 o = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
        return 0.5 + select(o, -o, d < float2(0.0));
    }

    static float3 evs_source_tap(texture2d<float> texA, texture2d<float> texB, sampler s,
                                 float2 uv, float lod, constant Uniforms &u) {
        if (u.frameA.z > 0.5) {
            float y = texA.sample(s, uv, level(0.0)).r;
            float2 cc = texB.sample(s, uv + u.outA.yz, level(0.0)).rg;
            float3 yuv = float3(y, cc.x, cc.y);
            return float3(dot(u.yuvR.xyz, yuv) + u.yuvR.w,
                          dot(u.yuvG.xyz, yuv) + u.yuvG.w,
                          dot(u.yuvB.xyz, yuv) + u.yuvB.w);
        }
        return texA.sample(s, uv, level(lod)).rgb;
    }

    // footprint: how much stored-frame uv one output pixel covers. When the picture is
    // being shrunk, four taps (plus mip levels where the texture has them) stand in for
    // a proper area filter so fine detail does not shimmer. A straightened picture is
    // shrunk by different amounts across the frame; there the taps move apart gradually,
    // so no line shows where they begin.
    static float3 evs_source(texture2d<float> texA, texture2d<float> texB, sampler s,
                             float2 uv, float2 footprint, bool straightened, constant Uniforms &u) {
        float2 texels = footprint * u.imageSize.xy;
        float m = max(texels.x, texels.y);
        if (m > 1.25) {
            float lod = max(log2(m) - 1.0, 0.0);
            float2 o = footprint * (straightened ? 0.25 * saturate((m - 1.25) * 4.0) : 0.25);
            float3 sum = evs_source_tap(texA, texB, s, uv + float2(-o.x, -o.y), lod, u);
            sum += evs_source_tap(texA, texB, s, uv + float2(o.x, -o.y), lod, u);
            sum += evs_source_tap(texA, texB, s, uv + float2(-o.x, o.y), lod, u);
            sum += evs_source_tap(texA, texB, s, uv + float2(o.x, o.y), lod, u);
            return sum * 0.25;
        }
        return evs_source_tap(texA, texB, s, uv, 0.0, u);
    }

    // Display uv -> where the file has that point, with the lens straightened. Also gives
    // the footprint of one output pixel there.
    static float2 evs_recorded(texture2d<float> lensTable, float2 uv, thread float2 &footprint, constant Uniforms &u) {
        int turns = int(u.outA.w + 0.5);
        float2 suv = evs_orient(uv, turns);
        footprint = abs(u.viewA.xy);
        if (turns == 1 || turns == 3) {
            footprint = float2(footprint.y, footprint.x);
        }
        // Before/after shows the file untouched, so with the bend it was shot with.
        if (u.lensA.x > 0.5 && u.frameA.y < 0.5) {
            return evs_lens(lensTable, u.lensA.y, suv, footprint);
        }
        return suv;
    }

    // ---------------------------------------------------------------- effects helpers

    // Smooth (B-spline) sample of one mip level, built from four bilinear taps.
    static float3 evs_bicubic_level(texture2d<float> t, sampler s, float2 uv, float lod, float2 baseSize) {
        float2 size = max(floor(baseSize / exp2(lod)), float2(1.0));
        float2 st = uv * size - 0.5;
        float2 i = floor(st);
        float2 f = st - i;
        float2 w0 = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0;
        float2 w1 = (3.0 * f * f * f - 6.0 * f * f + 4.0) / 6.0;
        float2 w2 = (-3.0 * f * f * f + 3.0 * f * f + 3.0 * f + 1.0) / 6.0;
        float2 w3 = f * f * f / 6.0;
        float2 g0 = w0 + w1;
        float2 g1 = w2 + w3;
        float2 p0 = (i - 0.5 + w1 / g0) / size;
        float2 p1 = (i + 1.5 + w3 / g1) / size;
        float3 r = t.sample(s, float2(p0.x, p0.y), level(lod)).rgb * (g0.x * g0.y);
        r += t.sample(s, float2(p1.x, p0.y), level(lod)).rgb * (g1.x * g0.y);
        r += t.sample(s, float2(p0.x, p1.y), level(lod)).rgb * (g0.x * g1.y);
        r += t.sample(s, float2(p1.x, p1.y), level(lod)).rgb * (g1.x * g1.y);
        return r;
    }

    // Continuous blur: blend the two nearest levels of a mip pyramid.
    static float3 evs_blur_sample(texture2d<float> t, sampler s, float2 uv, float lod, float2 baseSize) {
        float l0 = floor(lod);
        float3 a = evs_bicubic_level(t, s, uv, l0, baseSize);
        float3 b = evs_bicubic_level(t, s, uv, l0 + 1.0, baseSize);
        return mix(a, b, lod - l0);
    }

    static float evs_hash(float2 p) {
        float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
        p3 += dot(p3, float3(p3.y, p3.z, p3.x) + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    static float evs_value_noise(float2 p) {
        float2 i = floor(p);
        float2 f = p - i;
        f = f * f * (3.0 - 2.0 * f);
        float a = evs_hash(i);
        float b = evs_hash(i + float2(1.0, 0.0));
        float c = evs_hash(i + float2(0.0, 1.0));
        float d = evs_hash(i + float2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    // Distance from the frame centre: 0 in the middle, 1 in the corners.
    static float evs_edge_distance(float2 uv) {
        return length((uv - 0.5) * 2.0) * 0.70710678;
    }
    """#

    static let passes = #"""

    // What belongs to the file rather than the picture: noise and grain, which are fixed to
    // the image and not the screen, and a dither against banding at the output bit depth.
    static float3 evs_finish(float3 c, float2 uv, float2 position, constant Uniforms &u) {
        if (u.frameA.y < 0.5) {
            float2 suv = evs_orient(uv, int(u.outA.w + 0.5));
            if (u.noiseA.x > 0.0) {
                c = saturate(c + evs_sensor_noise(c, suv * u.imageSize.xy, u));
            }
            if (u.grainA.x > 0.0) {
                float2 gp = suv * u.imageSize.xy / u.grainA.y + float2(u.grainA.z * 37.0, u.grainA.z * 91.0);
                float n = evs_value_noise(gp) + evs_value_noise(gp * 1.93 + 17.0) - 1.0;
                float lg = dot(c, EVS_LUMA);
                c += n * u.grainA.x * (1.0 - 0.6 * lg * lg);
            }
        }
        if (u.grainA.w > 0.0) {
            float dn = evs_hash(position + float2(u.grainA.z * 13.0, 7.0)) + evs_hash(position + float2(31.0, u.grainA.z * 5.0 + 3.0)) - 1.0;
            c += dn * u.grainA.w;
        }
        return saturate(c);
    }

    // ---------------------------------------------------------------- main pass
    //
    // Used up to three times per frame: into the prepared picture when an effect needs one
    // to work on, into the small effects buffer (effects switched off by the uniforms) and
    // into the final target.

    fragment float4 evs_main_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> texA [[texture(0)]],
                                      texture2d<float> texB [[texture(1)]],
                                      texture3d<float> techLUT [[texture(2)]],
                                      texture3d<float> lookLUT [[texture(3)]],
                                      texture2d<float> smallTex [[texture(4)]],
                                      texture2d<float> glowTex [[texture(5)]],
                                      texture2d<float> lensTable [[texture(6)]],
                                      texture2d<float> prepared [[texture(7)]],
                                      texture2d<float> hazeTex [[texture(8)]],
                                      constant float4 *marks [[buffer(1)]],
                                      sampler lin [[sampler(0)]]) {
        float2 uv = in.pos.xy * u.viewA.xy + u.viewA.zw;
        bool preparing = u.stageA.y > 0.5;
        bool unfinished = u.stageA.z > 0.5;
        if (preparing || unfinished) {
            // The pixels along the rim repeat the picture's edge, for the samples between.
            uv = clamp(uv, float2(0.0), float2(1.0));
        } else if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
            float bg = u.outA.x;
            return float4(bg, bg, bg, 1.0);
        }

        float3 c;
        float overlay = 0.0;
        int start = int(u.stageA.x + 0.5);
        if (start == 2) {
            // The grade is done, and so is any blur.
            float4 ready = u.splitA.x > 0.0 ? evs_split(prepared, lin, uv, u) : evs_prepared(prepared, lin, uv, u);
            c = evs_compress(ready.rgb);
            overlay = ready.a;
        } else {
            // The grade and its masks belong to the picture, wherever the camera points.
            float2 seen = evs_camera(uv, u);
            float3 src;
            if (start == 1) {
                src = evs_prepared(prepared, lin, seen, u).rgb;
            } else {
                float2 footprint = float2(0.0);
                float2 at = evs_recorded(lensTable, seen, footprint, u);
                src = evs_source(texA, texB, lin, at, footprint, u.lensA.x > 0.5 && u.frameA.y < 0.5, u);
            }
            if (u.frameA.y > 0.5) {
                // Before/after: show the source untouched.
                c = saturate(src);
            } else {
                GradeResult g = evs_grade(src, seen, u, techLUT, lookLUT);
                c = g.color;
                overlay = g.overlay;
            }
        }
        if (preparing) {
            return float4(evs_expand(c), overlay);
        }

        if (u.frameA.y < 0.5) {
            float d = evs_edge_distance(uv);

            // Blur vignette: blur radius grows towards the edge of the frame.
            if (u.blurVigA.x > 0.0) {
                float v = smoothstep(u.blurVigA.y - u.blurVigA.z, u.blurVigA.y + u.blurVigA.z, d);
                float r = u.blurVigA.x * v * u.smallSize.y;
                if (r > 0.01) {
                    float lod = min(max(log2(max(r, 1.0)), 0.0), 6.0);
                    float3 blurred = evs_blur_sample(smallTex, lin, uv, lod, u.smallSize.xy);
                    c = mix(c, blurred, saturate(r));
                }
            }

            // Haze: part of the light spread wide, the rest where it was.
            if (u.hazeA.x > 0.0) {
                float2 hsize = max(floor(u.smallSize.xy * 0.5), float2(1.0));
                float3 spread = evs_bicubic_level(hazeTex, lin, uv, 0.0, hsize);
                c = evs_compress(mix(evs_expand(c), spread, u.hazeA.x));
            }

            // Glow: screen the blurred highlights back over the picture.
            if (u.glowA.x > 0.0) {
                float2 gsize = max(floor(u.smallSize.xy * 0.5), float2(1.0));
                float3 glow = evs_bicubic_level(glowTex, lin, uv, 0.0, gsize) * u.glowA.x;
                c = 1.0 - (1.0 - c) * (1.0 - saturate(glow));
            }

            // Light leaks reach the film in the camera, before anything a projector does.
            float2 place = (uv - 0.5) * float2(u.frameA.x, 1.0);
            if (u.filmA.z > 0.5) {
                c = evs_leaks(c, place, marks, u);
            }

            // Vignette.
            if (u.vigA.x != 0.0) {
                float v = smoothstep(u.vigA.y - u.vigA.z, u.vigA.y + u.vigA.z, d);
                if (u.vigA.x > 0.0) {
                    c *= 1.0 - u.vigA.x * v * 0.85;
                } else {
                    c += (1.0 - c) * (-u.vigA.x) * v * 0.6;
                }
            }

            // Old film.
            if (u.filmA.x != 0.0) {
                c = evs_flicker(c, place, u);
            }
            if (u.filmA.y > 0.5) {
                c = evs_film_marks(c, place, marks, u);
            }
        }

        // Coverage of the mask being edited.
        if (overlay > 0.0) {
            c = mix(c, float3(1.0, 0.16, 0.12), overlay * 0.45);
        }

        if (unfinished) {
            return float4(saturate(c), 1.0);
        }
        return float4(evs_finish(c, uv, in.pos.xy, u), 1.0);
    }

    // ---------------------------------------------------------------- pyramid

    // Halves one pyramid level into the next. Four bilinear taps cover a 4x4 block of
    // the level above, so nothing is skipped when a level has an odd size.
    fragment float4 evs_down_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> above [[texture(0)]],
                                      sampler lin [[sampler(0)]]) {
        float2 uv = in.pos.xy * u.viewA.xy;
        float2 o = u.viewA.xy * 0.5;
        float3 sum = above.sample(lin, uv + float2(-o.x, -o.y), level(0.0)).rgb;
        sum += above.sample(lin, uv + float2(o.x, -o.y), level(0.0)).rgb;
        sum += above.sample(lin, uv + float2(-o.x, o.y), level(0.0)).rgb;
        sum += above.sample(lin, uv + float2(o.x, o.y), level(0.0)).rgb;
        return float4(sum * 0.25, 1.0);
    }

    // ---------------------------------------------------------------- glow passes

    // Keep only the highlights of the small graded frame.
    fragment float4 evs_bright_fragment(VOut in [[stage_in]],
                                        constant Uniforms &u [[buffer(0)]],
                                        texture2d<float> smallTex [[texture(4)]],
                                        sampler lin [[sampler(0)]]) {
        float2 uv = in.pos.xy * u.viewA.xy + u.viewA.zw;
        float3 c = smallTex.sample(lin, uv, level(1.0)).rgb;
        float peak = max(c.r, max(c.g, c.b));
        float w = smoothstep(u.glowA.y - u.glowA.z, u.glowA.y + u.glowA.z, peak);
        return float4(c * w, 1.0);
    }

    // Sum several levels of a pyramid into one soft glow, or haze.
    fragment float4 evs_glow_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> brightTex [[texture(5)]],
                                      sampler lin [[sampler(0)]]) {
        float2 uv = in.pos.xy * u.viewA.xy + u.viewA.zw;
        float2 gsize = max(floor(u.smallSize.xy * 0.5), float2(1.0));
        float3 sum = float3(0.0);
        float wsum = 0.0;
        for (int k = 1; k <= 6; k++) {
            float dk = (float(k) - u.glowA.w) / u.hazeA.z;
            float w = exp(-0.5 * dk * dk);
            sum += evs_bicubic_level(brightTex, lin, uv, float(k), gsize) * w;
            wsum += w;
        }
        return float4(sum / wsum, 1.0);
    }

    // ---------------------------------------------------------------- export: RGB -> Y'CbCr planes

    fragment float4 evs_luma_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> rgbTex [[texture(0)]]) {
        uint2 p = uint2(in.pos.xy);
        float3 c = rgbTex.read(p).rgb;
        float y = dot(u.toY.xyz, c) + u.toY.w;
        return float4(y, 0.0, 0.0, 1.0);
    }

    // 4:2:0 with chroma sited at the left luma column, the H.264 / HEVC default.
    fragment float4 evs_chroma_fragment(VOut in [[stage_in]],
                                        constant Uniforms &u [[buffer(0)]],
                                        texture2d<float> rgbTex [[texture(0)]]) {
        int w = int(rgbTex.get_width());
        int h = int(rgbTex.get_height());
        int2 p = int2(in.pos.xy) * 2;
        int x0 = clamp(p.x - 1, 0, w - 1);
        int x1 = clamp(p.x, 0, w - 1);
        int x2 = clamp(p.x + 1, 0, w - 1);
        int y0 = clamp(p.y, 0, h - 1);
        int y1 = clamp(p.y + 1, 0, h - 1);
        float3 c = rgbTex.read(uint2(uint(x0), uint(y0))).rgb + rgbTex.read(uint2(uint(x0), uint(y1))).rgb;
        c += 2.0 * (rgbTex.read(uint2(uint(x1), uint(y0))).rgb + rgbTex.read(uint2(uint(x1), uint(y1))).rgb);
        c += rgbTex.read(uint2(uint(x2), uint(y0))).rgb + rgbTex.read(uint2(uint(x2), uint(y1))).rgb;
        c *= 0.125;
        float cb = dot(u.toCb.xyz, c) + u.toCb.w;
        float cr = dot(u.toCr.xyz, c) + u.toCr.w;
        return float4(cb, cr, 0.0, 1.0);
    }
    """#
}
