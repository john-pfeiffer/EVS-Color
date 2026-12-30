/// Metal source of the effects that work on the whole picture: the blurs, the echo, the
/// haze, the colour split and the noise.
///
/// Light adds up in linear light, not in the values sent to a screen, so everything that
/// mixes pixels does it there (`evs_expand`), with the highlights the grade has rolled off
/// opened up again. That is what keeps a lamp bright when it is smeared into a streak.
enum EffectShaders {
    /// Used by the main pass, so these come before it.
    static let helpers = #"""

    // ---------------------------------------------------------------- light

    // How far highlights open up: display white becomes 1 / (1 - this) times brighter.
    constant float EVS_HEADROOM = 0.8;

    // Display value -> light. One factor for all three channels, so hues stay put.
    static float3 evs_expand(float3 c) {
        float3 l = pow(saturate(c), float3(2.2));
        return l / (1.0 - EVS_HEADROOM * max(l.x, max(l.y, l.z)));
    }

    // The exact inverse, for light of any brightness.
    static float3 evs_compress(float3 l) {
        l = max(l, 0.0);
        return pow(l / (1.0 + EVS_HEADROOM * max(l.x, max(l.y, l.z))), float3(1.0 / 2.2));
    }

    // ---------------------------------------------------------------- the prepared picture

    // Folds positions past an edge back into the picture, so nothing dark or streaky
    // comes in from outside.
    static float2 evs_mirror(float2 uv) {
        return 1.0 - abs(1.0 - abs(uv));
    }

    // Reads the prepared texture at a picture position, averaging where it is shrunk.
    static float4 evs_prepared(texture2d<float> tex, sampler s, float2 uv, constant Uniforms &u) {
        float2 p = uv * u.stageMap.xy + u.stageMap.zw;
        float2 footprint = abs(u.viewA.xy * u.stageMap.xy);
        float m = max(footprint.x * u.stageSize.x, footprint.y * u.stageSize.y);
        if (m > 1.25) {
            float lod = max(log2(m) - 1.0, 0.0);
            float2 o = footprint * 0.25;
            float4 sum = tex.sample(s, p + float2(-o.x, -o.y), level(lod));
            sum += tex.sample(s, p + float2(o.x, -o.y), level(lod));
            sum += tex.sample(s, p + float2(-o.x, o.y), level(lod));
            sum += tex.sample(s, p + float2(o.x, o.y), level(lod));
            return sum * 0.25;
        }
        return tex.sample(s, p, level(0.0));
    }

    // The prepared picture with its colours parted. Each sample along the way takes its
    // share of red, green or blue from a smooth spectrum, so an edge gets a rainbow like
    // a lens gives it, not three copies.
    static float4 evs_split(texture2d<float> tex, sampler s, float2 uv, constant Uniforms &u) {
        float aspect = u.frameA.x;
        float2 off;
        float start;
        if (u.splitA.y < 0.5) {
            // Growing from nothing in the centre. All samples lie inwards, so none leave
            // the picture.
            float2 p = (uv - 0.5) * float2(aspect, 1.0);
            float corner = 0.5 * length(float2(aspect, 1.0));
            off = p * (length(p) / (corner * corner)) * u.splitA.x;
            start = -1.0;
        } else {
            off = float2(u.splitA.x, 0.0);
            start = -0.5;
        }
        float reach = length(off) * u.stageMap.y * u.stageSize.y;
        int n = int(clamp(ceil(reach) + 2.0, 3.0, 32.0));
        off.x /= aspect;
        float4 here = tex.sample(s, uv * u.stageMap.xy + u.stageMap.zw, level(0.0));
        float3 sum = float3(0.0);
        float3 weight = float3(0.0);
        for (int i = 0; i < n; i++) {
            float x = (float(i) + 0.5) / float(n);
            float2 q = evs_mirror(uv + off * (x + start));
            float3 w = float3(max(1.0 - 2.0 * x, 0.0), 1.0 - abs(2.0 * x - 1.0), max(2.0 * x - 1.0, 0.0));
            sum += tex.sample(s, q * u.stageMap.xy + u.stageMap.zw, level(0.0)).rgb * w;
            weight += w;
        }
        return float4(sum / weight, here.a);
    }

    // ---------------------------------------------------------------- noise

    // Three independent random numbers (0...1) for every lattice point and frame.
    static float3 evs_random3(int2 cell, int frame) {
        uint3 v = uint3(uint(cell.x + 32768), uint(cell.y + 32768), uint(frame));
        v = v * 1664525u + 1013904223u;
        v.x += v.y * v.z;
        v.y += v.z * v.x;
        v.z += v.x * v.y;
        v = v ^ (v >> 16u);
        v.x += v.y * v.z;
        v.y += v.z * v.x;
        v.z += v.x * v.y;
        return float3(v >> 8u) * (1.0 / 16777216.0);
    }

    // Bell-shaped noise with grains about one unit across, the same strength everywhere:
    // a plain blend between lattice points would show the lattice.
    static float3 evs_soft_noise(float2 p, int frame) {
        float2 base = floor(p);
        float2 f = p - base - 0.5;
        float3 sum = float3(0.0);
        float power = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                float2 d = float2(float(x), float(y)) - f;
                float w = exp(-1.6 * dot(d, d));
                sum += (evs_random3(int2(base) + int2(x, y), frame) - 0.5) * w;
                power += w * w;
            }
        }
        // A uniform number has a deviation of 1 / sqrt(12).
        return sum * (3.4641 / sqrt(power));
    }

    // Sensor noise. Each pixel counts light, so the shadows are the noisiest part, and
    // the colour noise is coarser than the noise in brightness, because a camera works
    // colour out from several pixels.
    static float3 evs_sensor_noise(float3 c, float2 pixel, constant Uniforms &u) {
        float pixelsPerOutput = u.noiseB.x;
        int frame = int(u.noiseA.w + 0.5);
        float size = max(u.noiseA.y, 1.0);
        // Seen from further away, grains smaller than a pixel average out.
        float seen = max(size, pixelsPerOutput);
        float seenColor = max(size * 2.2, pixelsPerOutput);
        float fine = evs_soft_noise(pixel / seen, frame).x * (size / seen);
        float3 coarse = evs_soft_noise(pixel / seenColor + 71.3, frame + 7919) * (size * 2.2 / seenColor);
        coarse -= dot(coarse, EVS_LUMA);
        float l = dot(c, EVS_LUMA);
        float strength = u.noiseA.x * mix(1.0, 0.22, smoothstep(0.0, 0.9, l)) * mix(0.45, 1.0, smoothstep(0.0, 0.08, l));
        return (float3(fine) * (1.0 - 0.35 * u.noiseA.z) + coarse * (0.7 * u.noiseA.z)) * strength;
    }
    """#

    static let passes = #"""

    // ---------------------------------------------------------------- blur passes

    // Where a point of the picture has moved after a stretch of the exposure. All three
    // movements add up: going t and then s is the same as going t + s, so a long smooth
    // streak can be built from a few short passes.
    static float2 evs_travel(float2 p, float t, int style, float3 direction) {
        if (style == 0) {
            return p * exp(t);
        }
        if (style == 1) {
            float c = cos(t);
            float s = sin(t);
            return float2(p.x * c - p.y * s, p.x * s + p.y * c);
        }
        if (style == 3) {
            // A shaken camera: a small shift with a small turn.
            return p + (direction.xy + direction.z * float2(-p.y, p.x)) * t;
        }
        return p + direction.xy * t;
    }

    // Eight samples along the movement. The next pass takes eight steps eight times as
    // long, so three passes add up to 512 evenly spaced samples.
    fragment float4 evs_smear_fragment(VOut in [[stage_in]],
                                       constant Uniforms &u [[buffer(0)]],
                                       texture2d<float> picture [[texture(0)]],
                                       sampler lin [[sampler(0)]]) {
        float2 shape = float2(u.frameA.x, 1.0);
        float2 uv = clamp((in.pos.xy * u.stageSize.zw - u.stageMap.zw) / u.stageMap.xy, float2(0.0), float2(1.0));
        float2 p = (uv - u.blurA.xy) * shape;
        int style = int(u.blurA.z + 0.5);
        float3 sum = float3(0.0);
        for (int i = 0; i < 8; i++) {
            float2 q = evs_travel(p, (float(i) - 3.5) * u.blurA.w, style, u.blurB.xyz);
            q = evs_mirror(q / shape + u.blurA.xy);
            sum += picture.sample(lin, q * u.stageMap.xy + u.stageMap.zw, level(0.0)).rgb;
        }
        // The coverage of the mask being edited is not part of the picture.
        return float4(sum * 0.125, picture.read(uint2(in.pos.xy)).a);
    }

    // ---------------------------------------------------------------- echo passes

    // A smaller copy of a frame as it was stored, for the frames after it.
    fragment float4 evs_keep_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> texA [[texture(0)]],
                                      texture2d<float> texB [[texture(1)]],
                                      sampler lin [[sampler(0)]]) {
        return float4(evs_source(texA, texB, lin, in.pos.xy * u.viewA.xy, u.viewA.xy, false, u), 1.0);
    }

    // Earlier frames are mixed in between linear light, where a bright background would
    // eat into a dark subject, and what the eye sees, where a trail over a dark background
    // would hardly show.
    static float3 evs_echo_in(float3 v, int profile) {
        float3 l = evs_decode(v, profile);
        return sign(l) * pow(abs(l), float3(0.6));
    }

    static float3 evs_echo_out(float3 v, int profile) {
        return evs_encode(sign(v) * pow(abs(v), float3(1.0 / 0.6)), profile);
    }

    // The current frame with earlier ones over it, before the grade. What stands still
    // comes out exactly as it was.
    fragment float4 evs_echo_fragment(VOut in [[stage_in]],
                                      constant Uniforms &u [[buffer(0)]],
                                      texture2d<float> texA [[texture(0)]],
                                      texture2d<float> texB [[texture(1)]],
                                      texture2d<float> lensTable [[texture(6)]],
                                      texture2d<float> copy1 [[texture(7)]],
                                      texture2d<float> copy2 [[texture(8)]],
                                      texture2d<float> copy3 [[texture(9)]],
                                      texture2d<float> copy4 [[texture(10)]],
                                      texture2d<float> copy5 [[texture(11)]],
                                      texture2d<float> copy6 [[texture(12)]],
                                      sampler lin [[sampler(0)]]) {
        float2 uv = clamp(in.pos.xy * u.viewA.xy + u.viewA.zw, float2(0.0), float2(1.0));
        float2 footprint = float2(0.0);
        float2 at = evs_recorded(lensTable, uv, footprint, u);
        int profile = int(u.inputA.x + 0.5);
        int copies = int(u.echoA.x + 0.5);
        float3 sum = evs_echo_in(evs_source(texA, texB, lin, at, footprint, u.lensA.x > 0.5, u), profile);
        if (copies > 0) {
            sum += evs_echo_in(copy1.sample(lin, at, level(0.0)).rgb, profile) * u.echoA.y;
        }
        if (copies > 1) {
            sum += evs_echo_in(copy2.sample(lin, at, level(0.0)).rgb, profile) * u.echoA.z;
        }
        if (copies > 2) {
            sum += evs_echo_in(copy3.sample(lin, at, level(0.0)).rgb, profile) * u.echoA.w;
        }
        if (copies > 3) {
            sum += evs_echo_in(copy4.sample(lin, at, level(0.0)).rgb, profile) * u.echoB.x;
        }
        if (copies > 4) {
            sum += evs_echo_in(copy5.sample(lin, at, level(0.0)).rgb, profile) * u.echoB.y;
        }
        if (copies > 5) {
            sum += evs_echo_in(copy6.sample(lin, at, level(0.0)).rgb, profile) * u.echoB.z;
        }
        return float4(evs_echo_out(sum * u.echoB.w, profile), 1.0);
    }

    // ---------------------------------------------------------------- haze pass

    // The small graded frame as light, for spreading over the picture.
    fragment float4 evs_light_fragment(VOut in [[stage_in]],
                                       constant Uniforms &u [[buffer(0)]],
                                       texture2d<float> smallTex [[texture(4)]],
                                       sampler lin [[sampler(0)]]) {
        return float4(evs_expand(smallTex.sample(lin, in.pos.xy * u.viewA.xy, level(1.0)).rgb), 1.0);
    }
    """#
}
