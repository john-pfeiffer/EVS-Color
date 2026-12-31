/// Metal source of the effects that imitate a medium or an accident: camera shake, old
/// film, light leaks and glitches.
///
/// Where things are and when is decided in `EffectMotion`; this only draws them.
enum StyleShaders {
    /// Used by the main pass, so these come before it.
    static let helpers = #"""

    // ---------------------------------------------------------------- camera

    // Position in the frame -> position in the picture, for a camera that has moved.
    static float2 evs_camera(float2 uv, constant Uniforms &u) {
        if (u.poseB.x < 0.5) {
            return uv;
        }
        float2 shape = float2(u.frameA.x, 1.0);
        float2 p = (uv - 0.5) * shape;
        float2 q = float2(p.x * u.poseA.z - p.y * u.poseA.w, p.x * u.poseA.w + p.y * u.poseA.z) + u.poseA.xy;
        return clamp(q / shape + 0.5, float2(0.0), float2(1.0));
    }

    // ---------------------------------------------------------------- light leaks

    // Stray light on the film, added to the picture as light. A film's layers lie one
    // over the other with red on the open side, so weak light is deep red, and as it gets
    // stronger it reaches the green layer and then the blue: orange, yellow, white.
    static float3 evs_leaks(float3 c, float2 p, constant float4 *marks, constant Uniforms &u) {
        int first = int(u.filmA.y + 0.5) * 3;
        int count = int(u.filmA.z + 0.5);
        float3 l = float3(0.0);
        for (int i = 0; i < count; i++) {
            float4 a = marks[first + i * 2];
            float4 b = marks[first + i * 2 + 1];
            float2 d = p - a.xy;
            float2 q = float2(d.x * a.z + d.y * a.w, -d.x * a.w + d.y * a.z) * b.xy;
            // Bent, so that no two edges are alike.
            q.y += 0.35 * sin(q.x * 1.7 + b.w) + 0.16 * sin(q.x * 3.9 + b.w * 2.3);
            q.x += 0.25 * sin(q.y * 1.3 + b.w * 1.7);
            float r = dot(q, q);
            // A core with a long tail, and faint streaks across it.
            float e = b.z * (0.8 * exp(-1.1 * r) + 0.2 / ((1.0 + 0.6 * r) * (1.0 + 0.6 * r)));
            e *= 0.82 + 0.36 * evs_value_noise(float2(q.x * 2.3 + b.w * 5.0, q.y * 0.35 + b.w));
            // Each gap has its own colour: some light is golden, some a deeper red.
            float deep = fract(b.w * 0.618);
            l += float3(2.3 * e, (1.30 - 0.60 * deep) * pow(e, 1.65), 0.5 * pow(e, 2.5) + 0.06 * deep * e);
        }
        // Fitting a strong red into the range pulls the other colours down with it, but on
        // film light only ever adds.
        return max(c, evs_compress(evs_expand(c) + l));
    }

    // ---------------------------------------------------------------- old film

    // How much of a pixel `f` wide is covered by a line of half-width `w`, `d` from its
    // middle. Drawn like this a thin line gets fainter in a small picture, not fatter.
    static float evs_line(float d, float w, float f) {
        return saturate((min(d + 0.5 * f, w) - max(d - 0.5 * f, -w)) / f);
    }

    // Dust, hairs and scratches. Each lets the lamp through or holds it back. Dust is a
    // little out of focus, because it lies on the film and not in the picture.
    static float3 evs_film_marks(float3 c, float2 p, constant float4 *marks, constant Uniforms &u) {
        int count = int(u.filmA.y + 0.5);
        float soft = max(0.0011, 0.9 * abs(u.viewA.y));
        // Hairs and scratches are finer than dust and drawn sharper.
        float fine = max(0.00055, abs(u.viewA.y));
        for (int i = 0; i < count; i++) {
            float4 a = marks[i * 3];
            float4 b = marks[i * 3 + 1];
            float4 e = marks[i * 3 + 2];
            float size = a.z;
            float2 d = p - a.xy;
            int kind = int(b.x + 0.5);
            float cover = 0.0;
            float3 light = float3(0.96, 0.95, 0.92);
            if (kind == 2) {
                // A scratch runs along the film: straight, and leaning as far as it moved
                // sideways since the frame before.
                float x = abs(d.x - a.w * d.y);
                if (x > e.x * 2.0 + fine || abs(d.y) > size) {
                    continue;
                }
                float ends = 1.0 - smoothstep(-0.05, 0.0, abs(d.y) - size);
                // Broken off in places and gritty all along, differently on every frame.
                float hold = -0.35 + 0.95 * b.y;
                float gaps = smoothstep(hold - 0.18, hold + 0.18, evs_value_noise(float2(p.y * 4.5 + b.w * 17.0, b.w * 5.0)));
                float grit = 0.5 + 0.5 * evs_value_noise(float2(p.y * 150.0 + b.w * 31.0, b.w * 9.0));
                float wide = e.x * (0.55 + 0.9 * evs_value_noise(float2(p.y * 13.0 + b.w * 3.0, b.w * 2.0)));
                cover = evs_line(x, wide, fine) * ends * gaps * grit;
                // A deep one has reached the film's colours.
                if (e.y > 0.5) {
                    light = e.y > 0.75 ? float3(0.80, 0.90, 1.0) : float3(0.78, 0.95, 0.82);
                }
            } else {
                float2 q = float2(d.x * cos(a.w) + d.y * sin(a.w), -d.x * sin(a.w) + d.y * cos(a.w));
                if (kind == 1) {
                    if (dot(d, d) > size * size * 2.2 + fine * fine * 4.0) {
                        continue;
                    }
                    float x = clamp(q.x / size, -1.0, 1.0);
                    // One lazy curve, one that turns the other way, and a slow unevenness.
                    float other = sin(b.w * 7.0) * 0.45;
                    float wave = evs_value_noise(float2(x * 1.3 + b.w, b.w)) - 0.5;
                    float bend = b.y * 0.55 * (1.0 - x * x) + other * (x * x * x - x) + 0.22 * wave * (1.0 - x * x);
                    float slope = -1.1 * b.y * x + other * (3.0 * x * x - 1.0);
                    float off = length(float2(max(abs(q.x) - size, 0.0), (q.y - bend * size) / sqrt(1.0 + slope * slope)));
                    // Thinner towards the ends, and never quite even.
                    float wide = e.x * (0.6 + 0.8 * evs_value_noise(float2(x * 2.1 + b.w * 3.0, b.w)))
                        * sqrt(max(1.0 - x * x * x * x, 0.0));
                    cover = evs_line(off, wide, fine);
                } else {
                    if (dot(d, d) > size * size * 3.2 + soft * soft * 16.0) {
                        continue;
                    }
                    // An outline eaten away unevenly.
                    q.x /= 1.0 + 0.7 * abs(b.y);
                    float2 n = q / size;
                    float ragged = 0.55 + 0.75 * evs_value_noise(n * 1.4 + b.w) + 0.25 * evs_value_noise(n * 4.1 + b.w * 1.9);
                    cover = 1.0 - smoothstep(size * ragged * 0.8 - soft, size * ragged * 1.1 + soft, length(q));
                    // Thicker in some places than in others.
                    cover *= 0.72 + 0.4 * evs_value_noise(n * 2.3 + b.w * 3.1);
                    cover *= min(size / soft, 1.0);
                }
            }
            if (b.z > 0.0) {
                c = mix(c, light, cover * b.z);
            } else {
                c *= 1.0 - cover * -b.z;
            }
        }
        return c;
    }

    // The lamp flickers, and not quite evenly over the frame.
    static float3 evs_flicker(float3 c, float2 p, constant Uniforms &u) {
        float stops = u.filmA.x * (1.15 - 0.45 * dot(p, p));
        return evs_compress(evs_expand(c) * exp2(stops));
    }
    """#

    static let passes = #"""

    // ---------------------------------------------------------------- glitch

    static float3 evs_to_ycc(float3 c) {
        float y = dot(c, EVS_LUMA);
        return float3(y, (c.b - y) / 1.8556, (c.r - y) / 1.5748);
    }

    static float3 evs_from_ycc(float3 v) {
        float r = v.x + 1.5748 * v.z;
        float b = v.x + 1.8556 * v.y;
        return float3(r, (v.x - EVS_LUMA.r * r - EVS_LUMA.b * b) / EVS_LUMA.g, b);
    }

    static float3 evs_finished(texture2d<float> tex, sampler s, float2 uv, constant Uniforms &u) {
        return tex.sample(s, saturate(uv) * u.stageMap.xy + u.stageMap.zw, level(0.0)).rgb;
    }

    // A digital video with pieces of its data lost. A decoder carries on with whatever it
    // has: runs of blocks fetched from the wrong place, colour that lags behind brightness,
    // blocks with no detail left. Everything keeps to the grid of blocks.
    static float3 evs_digital(texture2d<float> tex, sampler s, float2 uv, constant Uniforms &u) {
        float strength = u.glitchA.x;
        if (strength <= 0.0) {
            return evs_finished(tex, s, uv, u);
        }
        int pattern = int(u.glitchA.y + 0.5);
        float aspect = u.frameA.x;
        // Size makes the blocks larger or smaller, and nothing else: how far things are
        // thrown and how much of the picture is hit stay as they are.
        float larger = u.glitchB.w;
        float block = larger / 45.0;
        float2 grid = float2(uv.x * aspect, uv.y) / block;
        int2 cell = int2(floor(grid));
        float columns = aspect / block;

        float2 shift = float2(0.0);
        float2 colorShift = float2(0.0);
        float coarse = 0.0;
        float3 cast = float3(0.0);
        float streak = -1.0;

        // Runs of three heights: single rows, pairs and big slabs.
        for (int k = 0; k < 3; k++) {
            int tall = k == 0 ? 1 : (k == 1 ? 3 : 7);
            int row = (cell.y + 64 + int(evs_random3(int2(k, 5), pattern).x * 7.0)) / tall;
            float3 r = evs_random3(int2(row, 10 + k), pattern);
            float likely = strength * (k == 0 ? 0.30 : (k == 1 ? 0.34 : 0.30));
            if (r.x >= likely) {
                continue;
            }
            float3 q = evs_random3(int2(row, 20 + k), pattern);
            float from = floor((r.y * 1.3 - 0.3) * columns);
            float run = floor((0.12 + 0.75 * r.z * r.z) * columns);
            // The end of a run is ragged: the lower rows of a slab stop earlier.
            run -= floor(evs_random3(int2(cell.y, 30 + k), pattern).x * 5.0);
            if (float(cell.x) < from || float(cell.x) >= from + run) {
                continue;
            }
            float reach = k == 2 ? 0.16 : 0.09;
            shift = floor(float2((q.x - 0.5) * 2.0 * reach, (q.y - 0.5) * 0.10) / block * 2.0) * 0.5 * block;
            colorShift = floor(float2((q.y - 0.5) * 0.22, 0.0) / block) * block;
            if (q.z < 0.22 && k == 0) {
                streak = from * block / aspect;
            } else if (q.z < 0.42) {
                coarse = 0.5;
            } else if (q.z > 0.93 && k < 2) {
                cast = float3(0.0, r.y < 0.5 ? 0.08 : -0.06, r.z < 0.5 ? -0.09 : 0.07);
            }
        }

        // Single blocks torn out around the runs.
        float3 one = evs_random3(cell, pattern + 3);
        float cluster = evs_value_noise(float2(cell) * 0.17 * larger + float(pattern % 97));
        if (one.x < strength * 0.75 * smoothstep(0.68, 0.92, cluster)) {
            shift += float2(floor((one.y - 0.5) * 8.0), floor((one.z - 0.5) * 4.0)) * block;
            coarse = one.z < 0.45 ? 0.25 : coarse;
        }

        float2 at = uv;
        if (coarse > 0.0) {
            // Only the coarsest detail came through: a few flat steps in every block.
            float2 g = (floor(grid / coarse) + 0.5) * coarse * block;
            at = float2(g.x / aspect, g.y);
        }
        if (streak >= 0.0) {
            // The last good column goes on and on.
            at.x = streak + (uv.x - streak) * 0.02;
        }
        shift.x /= aspect;
        colorShift.x /= aspect;
        // What lies past one edge comes from the other, as it does in a frame's memory.
        float3 light = evs_to_ycc(evs_finished(tex, s, fract(at + shift), u));
        float3 color = evs_to_ycc(evs_finished(tex, s, fract(at + shift + colorShift), u));
        return saturate(evs_from_ycc(float3(light.x, color.y, color.z) + cast));
    }

    // Worn video tape. Brightness and colour are recorded apart: brightness is a little
    // soft with a hard edge added back, colour is smeared sideways and arrives late. The
    // lines do not start at quite the same place, and where the coating is gone there is
    // nothing to read at all.
    static float3 evs_tape(texture2d<float> tex, sampler s, float2 uv, constant Uniforms &u) {
        float amount = u.glitchA.w;
        float strength = u.glitchA.x;
        float time = u.glitchB.x;
        int frame = int(u.glitchB.y + 0.5);
        // Size is the width of a line, and of everything that lies along the lines.
        float larger = u.glitchB.w;
        float lines = 480.0 / larger;
        float row = floor(uv.y * lines);

        // Lines out of step: slow waves, a little unrest, and the bend at the top.
        float wave = evs_value_noise(float2(uv.y * 7.0, time * 2.1)) - 0.5;
        float ripple = evs_value_noise(float2(uv.y * 60.0 / larger, time * 13.0)) - 0.5;
        float unrest = evs_random3(int2(int(row), 1), frame).x - 0.5;
        float dx = amount * (0.0035 * wave + 0.0016 * ripple + 0.0009 * unrest);
        dx += amount * 0.010 * exp(-uv.y * 28.0) * (evs_value_noise(float2(time * 3.0, 4.0)) - 0.3);

        // A crease in the tape runs through the picture while it is at its worst.
        float place = fract(u.glitchB.z + time * 0.37);
        float d = (uv.y - (place * 1.3 - 0.15)) / 0.038;
        float crease = strength * exp(-d * d);
        // Its lines are pulled aside together, further towards the middle, and frayed.
        dx += crease * crease * (0.045 + 0.012 * unrest) + crease * 0.006 * ripple;

        // Where the heads change over, at the very bottom.
        float over = smoothstep(0.982, 0.99, uv.y + 0.004 * (evs_value_noise(float2(time * 9.0, 8.0)) - 0.5)) * amount;
        dx += over * (0.03 + 0.05 * evs_value_noise(float2(uv.y * 240.0, time * 31.0)));

        float2 at = float2(uv.x + dx, uv.y);

        // Brightness: about 330 lines across.
        float w = 0.0024 * amount;
        float3 c0 = evs_finished(tex, s, at, u);
        float near = dot(c0, EVS_LUMA) * 0.4;
        near += dot(evs_finished(tex, s, at + float2(-w, 0.0), u), EVS_LUMA) * 0.3;
        near += dot(evs_finished(tex, s, at + float2(w, 0.0), u), EVS_LUMA) * 0.3;
        float wide = 0.5 * (dot(evs_finished(tex, s, at + float2(-4.0 * w, 0.0), u), EVS_LUMA)
                            + dot(evs_finished(tex, s, at + float2(3.0 * w, 0.0), u), EVS_LUMA));
        float y = near + (near - wide) * 0.45 * amount;

        // Colour: far fewer, and late.
        float2 color = float2(0.0);
        float sum = 0.0;
        for (int i = 0; i < 9; i++) {
            float k = (float(i) - 4.0) / 4.0;
            float g = exp(-2.0 * k * k);
            float2 q = at + float2(amount * (-0.0110 + 0.0200 * k) - crease * 0.02, amount * 0.0032);
            color += evs_to_ycc(evs_finished(tex, s, q, u)).yz * g;
            sum += g;
        }
        color /= sum;

        // Noise lies along the lines. That in the colour is broad and blotchy.
        float2 lie = float2(uv.x * 210.0 * u.frameA.x / larger, row);
        float hiss = evs_soft_noise(lie * float2(1.0, 0.8), frame).x;
        float2 blotch = evs_soft_noise(float2(uv.x * 17.0 * u.frameA.x / larger, row * 0.16), frame + 311).xy;
        y += amount * hiss * 0.028 * (1.2 - y);
        color *= 1.0 - 0.12 * amount + amount * 0.10 * blotch.x;
        color += amount * 0.013 * blotch;

        // Dropouts: a line goes white at once and recovers slowly.
        float lost = 0.0;
        for (int i = 0; i < 2; i++) {
            int band = int(row) / (i + 1);
            float3 r = evs_random3(int2(band, 40 + i), frame);
            float likely = amount * (0.0011 + 0.012 * strength) + crease * crease * 0.45 + over * 0.25;
            if (r.x < likely) {
                float along = uv.x - r.y * 1.15 + 0.1;
                float tail = 0.015 + 0.10 * r.z * r.z;
                float bits = 0.55 + 0.45 * evs_value_noise(float2(uv.x * 420.0 / larger, row + r.z * 91.0));
                lost = max(lost, step(0.0, along) * exp(-along / tail) * bits);
            }
        }
        // In the crease the heads read mostly noise: short bright and dark dashes.
        float dash = evs_soft_noise(float2(uv.x * 95.0 * u.frameA.x / larger + 31.0 * unrest, row * 1.0), frame + 77).x;
        float torn = crease * crease * smoothstep(0.1, 0.9, crease + 0.35 * evs_random3(int2(int(row), 4), frame).y);
        y = mix(y, clamp(y * 0.75 + 0.18 + dash * 0.30, 0.0, 1.0), torn * 0.75);
        y = mix(y, 0.92, lost * 0.85);
        color *= 1.0 - 0.8 * lost - 0.5 * min(crease, 1.0);

        // Tape does not hold a deep black.
        y = y * (1.0 - 0.045 * amount) + 0.03 * amount;
        return saturate(evs_from_ycc(float3(y, color)));
    }

    // The last pass while a glitch is on: takes the finished picture apart, then adds what
    // belongs to the file itself.
    fragment float4 evs_glitch_fragment(VOut in [[stage_in]],
                                        constant Uniforms &u [[buffer(0)]],
                                        texture2d<float> picture [[texture(0)]],
                                        sampler lin [[sampler(0)]]) {
        float2 uv = in.pos.xy * u.viewA.xy + u.viewA.zw;
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
            float bg = u.outA.x;
            return float4(bg, bg, bg, 1.0);
        }
        float3 c = u.glitchA.z < 0.5 ? evs_digital(picture, lin, uv, u) : evs_tape(picture, lin, uv, u);
        return float4(evs_finish(c, uv, in.pos.xy, u), 1.0);
    }
    """#
}
