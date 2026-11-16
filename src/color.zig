const std = @import("std");

pub const Metric = enum { oklab, yiq };

pub const OKLAB_MAX_DELTA2: f32 = 1.0;
/// Max of the weighted YIQ² delta (odiff/pixelmatch convention:
/// `maxDelta = 35215 * threshold^2` — the constant is already squared).
pub const YIQ_MAX_DELTA2: f32 = 35215.0;

const LN2: f32 = 0.6931471805599453;
const INV_LN2_2: f32 = 2.0 / 0.6931471805599453; // 2/ln2 for log2 via atanh series

/// exp2(x) on x ∈ [-140, 1]: floor-split + degree-7 poly for 2^r, r∈[0,1).
/// Max abs error ~1.3e-6 on the polynomial part.
fn exp2v(comptime N: usize, x: @Vector(N, f32)) @Vector(N, f32) {
    const i_f = @floor(x);
    var i: @Vector(N, i32) = @intFromFloat(i_f);
    i = @max(i, @as(@Vector(N, i32), @splat(-126)));
    const r = x - @as(@Vector(N, f32), @floatFromInt(i));

    // 2^r Taylor coefficients (ln2^k / k!), Horner.
    var p: @Vector(N, f32) = @splat(1.5252733804059841e-5);
    p = p * r + @as(@Vector(N, f32), @splat(0.00015403530393381608));
    p = p * r + @as(@Vector(N, f32), @splat(0.0013333558146428443));
    p = p * r + @as(@Vector(N, f32), @splat(0.009618129107628477));
    p = p * r + @as(@Vector(N, f32), @splat(0.05550410866482158));
    p = p * r + @as(@Vector(N, f32), @splat(0.2402265069591007));
    p = p * r + @as(@Vector(N, f32), @splat(LN2));
    p = p * r + @as(@Vector(N, f32), @splat(1.0));

    const scale_bits: @Vector(N, u32) = @bitCast((i + @as(@Vector(N, i32), @splat(127))) << @splat(23));
    const scale: @Vector(N, f32) = @bitCast(scale_bits);
    return p * scale;
}

/// log2(x) for x > 0, accurate to ~1.5e-7 absolute.
/// x = m·2^e with m∈[1,2); log2(m) via atanh series in y=(m-1)/(m+1)∈[0,1/3).
fn log2v(comptime N: usize, x: @Vector(N, f32)) @Vector(N, f32) {
    const bits: @Vector(N, u32) = @bitCast(x);
    const e_bits: @Vector(N, i32) = @bitCast(bits >> @splat(23));
    const e = e_bits - @as(@Vector(N, i32), @splat(127));
    const m_bits = (bits & @as(@Vector(N, u32), @splat(0x7FFFFF))) | @as(@Vector(N, u32), @splat(0x3F800000));
    const m: @Vector(N, f32) = @bitCast(m_bits);

    const one: @Vector(N, f32) = @splat(1.0);
    const y = (m - one) / (m + one);
    const s = y * y;

    // log2(1+t) = (2/ln2)·(y + y³/3 + y⁵/5 + ... + y¹³/13), odd powers via s = y².
    var p: @Vector(N, f32) = @splat(1.0 / 13.0);
    p = p * s + @as(@Vector(N, f32), @splat(1.0 / 11.0));
    p = p * s + @as(@Vector(N, f32), @splat(1.0 / 9.0));
    p = p * s + @as(@Vector(N, f32), @splat(1.0 / 7.0));
    p = p * s + @as(@Vector(N, f32), @splat(1.0 / 5.0));
    p = p * s + @as(@Vector(N, f32), @splat(1.0 / 3.0));
    p = p * s + one;

    return @as(@Vector(N, f32), @floatFromInt(e)) + y * p * @as(@Vector(N, f32), @splat(INV_LN2_2));
}

/// cbrt(x) for x ∈ [0,1]: bit-hack seed + 2 Halley iterations (f32-exact for
/// our purposes; x==0 handled by select).
fn cbrtv(comptime N: usize, x: @Vector(N, f32)) @Vector(N, f32) {
    const bits: @Vector(N, u32) = @bitCast(x);
    const seed: @Vector(N, f32) = @bitCast(bits / @as(@Vector(N, u32), @splat(3)) + @as(@Vector(N, u32), @splat(0x2A51067F)));
    var y = seed;
    inline for (0..2) |_| {
        const y3 = y * y * y;
        y = y * (y3 + x + x) / (y3 + y3 + x);
    }
    return @select(f32, x == @as(@Vector(N, f32), @splat(0.0)), @as(@Vector(N, f32), @splat(0.0)), y);
}

/// srgb-encoded channel (0..1 float, already alpha-blended) → linear.
fn srgbToLinearV(comptime N: usize, x: @Vector(N, f32)) @Vector(N, f32) {
    const inv255: @Vector(N, f32) = @splat(1.0 / 255.0);
    const lo = x * inv255 * @as(@Vector(N, f32), @splat(255.0 / 12.92)) * inv255;
    const base = (x * inv255 + @as(@Vector(N, f32), @splat(0.055))) * @as(@Vector(N, f32), @splat(1.0 / 1.055));
    const hi = exp2v(N, log2v(N, base) * @as(@Vector(N, f32), @splat(2.4)));
    return @select(f32, x * inv255 <= @as(@Vector(N, f32), @splat(0.04045)), lo, hi);
}

/// White-blended srgb u32 pixels → Oklab {L, a, b} (vector, all-FMA path).
fn toLabV(comptime N: usize, px: @Vector(N, u32)) [3]@Vector(N, f32) {
    const bmask: @Vector(N, u32) = @splat(0xFF);
    const c_r: @Vector(N, f32) = @floatFromInt(px & bmask);
    const c_g: @Vector(N, f32) = @floatFromInt((px >> @splat(8)) & bmask);
    const c_b: @Vector(N, f32) = @floatFromInt((px >> @splat(16)) & bmask);
    const c_a: @Vector(N, f32) = @floatFromInt(px >> @splat(24));

    const alpha = c_a * @as(@Vector(N, f32), @splat(1.0 / 255.0));
    const white: @Vector(N, f32) = @splat(255.0);
    // blend channel onto white: 255 + (c - 255)·α  (== odiff blendChannelWhite)
    const br = white + (c_r - white) * alpha;
    const bg = white + (c_g - white) * alpha;
    const bb = white + (c_b - white) * alpha;

    const lr = srgbToLinearV(N, br);
    const lg = srgbToLinearV(N, bg);
    const lb = srgbToLinearV(N, bb);

    const l_ = cbrtv(N, lr * @as(@Vector(N, f32), @splat(0.4122214708)) +
        lg * @as(@Vector(N, f32), @splat(0.5363325363)) +
        lb * @as(@Vector(N, f32), @splat(0.0514459929)));
    const m_ = cbrtv(N, lr * @as(@Vector(N, f32), @splat(0.2119034982)) +
        lg * @as(@Vector(N, f32), @splat(0.6806995451)) +
        lb * @as(@Vector(N, f32), @splat(0.1073969566)));
    const s_ = cbrtv(N, lr * @as(@Vector(N, f32), @splat(0.0883024619)) +
        lg * @as(@Vector(N, f32), @splat(0.2817188376)) +
        lb * @as(@Vector(N, f32), @splat(0.6299787005)));

    return .{
        l_ * @as(@Vector(N, f32), @splat(0.2104542553)) +
            m_ * @as(@Vector(N, f32), @splat(0.793617785)) -
            s_ * @as(@Vector(N, f32), @splat(0.0040720468)),
        l_ * @as(@Vector(N, f32), @splat(1.9779984951)) -
            m_ * @as(@Vector(N, f32), @splat(2.428592205)) +
            s_ * @as(@Vector(N, f32), @splat(0.4505937099)),
        l_ * @as(@Vector(N, f32), @splat(0.0259040371)) +
            m_ * @as(@Vector(N, f32), @splat(0.7827717662)) -
            s_ * @as(@Vector(N, f32), @splat(0.808675766)),
    };
}

/// Squared Oklab deltaE per lane.
pub fn deltaE2OklabV(comptime N: usize, pa: @Vector(N, u32), pb: @Vector(N, u32)) @Vector(N, f32) {
    const a = toLabV(N, pa);
    const b = toLabV(N, pb);
    const dl = a[0] - b[0];
    const da = a[1] - b[1];
    const db = a[2] - b[2];
    return dl * dl + da * da + db * db;
}

/// Squared YIQ delta per lane (odiff metric; max = 35215).
pub fn deltaE2YiqV(comptime N: usize, pa: @Vector(N, u32), pb: @Vector(N, u32)) @Vector(N, f32) {
    const bmask: @Vector(N, u32) = @splat(0xFF);
    const white: @Vector(N, f32) = @splat(255.0);

    const ya, const ia, const qa = yiqOf(N, pa, bmask, white);
    const yb, const ib, const qb = yiqOf(N, pb, bmask, white);

    const dy = ya - yb;
    const di = ia - ib;
    const dq = qa - qb;
    return dy * dy * @as(@Vector(N, f32), @splat(0.5053)) +
        di * di * @as(@Vector(N, f32), @splat(0.299)) +
        dq * dq * @as(@Vector(N, f32), @splat(0.1957));
}

fn yiqOf(comptime N: usize, px: @Vector(N, u32), bmask: @Vector(N, u32), white: @Vector(N, f32)) struct { @Vector(N, f32), @Vector(N, f32), @Vector(N, f32) } {
    const c_r: @Vector(N, f32) = @floatFromInt(px & bmask);
    const c_g: @Vector(N, f32) = @floatFromInt((px >> @splat(8)) & bmask);
    const c_b: @Vector(N, f32) = @floatFromInt((px >> @splat(16)) & bmask);
    const c_a: @Vector(N, f32) = @floatFromInt(px >> @splat(24));
    const alpha = c_a * @as(@Vector(N, f32), @splat(1.0 / 255.0));
    const r = white + (c_r - white) * alpha;
    const g = white + (c_g - white) * alpha;
    const b = white + (c_b - white) * alpha;
    return .{
        r * @as(@Vector(N, f32), @splat(0.29889531)) + g * @as(@Vector(N, f32), @splat(0.58662247)) + b * @as(@Vector(N, f32), @splat(0.11448223)),
        r * @as(@Vector(N, f32), @splat(0.59597799)) - g * @as(@Vector(N, f32), @splat(0.27417610)) - b * @as(@Vector(N, f32), @splat(0.32180189)),
        r * @as(@Vector(N, f32), @splat(0.21147017)) - g * @as(@Vector(N, f32), @splat(0.52261711)) + b * @as(@Vector(N, f32), @splat(0.31114694)),
    };
}

/// Squared delta for a vector of pixel pairs under the chosen metric.
pub fn deltaE2V(comptime N: usize, metric: Metric, pa: @Vector(N, u32), pb: @Vector(N, u32)) @Vector(N, f32) {
    return switch (metric) {
        .oklab => deltaE2OklabV(N, pa, pb),
        .yiq => deltaE2YiqV(N, pa, pb),
    };
}

pub fn maxDelta2(metric: Metric) f32 {
    return switch (metric) {
        .oklab => OKLAB_MAX_DELTA2,
        .yiq => YIQ_MAX_DELTA2,
    };
}

// ---- scalar helpers (AA detection, tests) ----

fn srgbToLinearS(c: f64) f64 {
    const x = c / 255.0;
    return if (x <= 0.04045) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
}

fn blendChannelS(c: f64, a: f64) f64 {
    return 255.0 + (c - 255.0) * a;
}

/// Scalar Oklab for one u32 pixel (alpha-blended onto white).
pub fn labOf(px: u32) [3]f64 {
    const a = @as(f64, @floatFromInt((px >> 24) & 0xFF)) / 255.0;
    const r = srgbToLinearS(blendChannelS(@floatFromInt(px & 0xFF), a));
    const g = srgbToLinearS(blendChannelS(@floatFromInt((px >> 8) & 0xFF), a));
    const b = srgbToLinearS(blendChannelS(@floatFromInt((px >> 16) & 0xFF), a));
    const l = std.math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    const m = std.math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    const s = std.math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    return .{
        0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
        1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
        0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
    };
}

/// Lightness used by AA detection (Oklab L).
pub fn lightness(px: u32) f64 {
    return labOf(px)[0];
}

/// Scalar squared deltaE (reference implementation for tests).
pub fn deltaE2Scalar(px_a: u32, px_b: u32) f64 {
    const a = labOf(px_a);
    const b = labOf(px_b);
    const dl = a[0] - b[0];
    const da = a[1] - b[1];
    const db = a[2] - b[2];
    return dl * dl + da * da + db * db;
}

/// YIQ brightness delta (signed), scalar — kept for parity checks vs odiff.
pub fn yiqBrightnessDelta(px_a: u32, px_b: u32) f64 {
    const ya = yOf(px_a);
    const yb = yOf(px_b);
    return ya - yb;
}

fn yOf(px: u32) f64 {
    const a = @as(f64, @floatFromInt((px >> 24) & 0xFF)) / 255.0;
    const r = blendChannelS(@floatFromInt(px & 0xFF), a);
    const g = blendChannelS(@floatFromInt((px >> 8) & 0xFF), a);
    const b = blendChannelS(@floatFromInt((px >> 16) & 0xFF), a);
    return 0.29889531 * r + 0.58662247 * g + 0.11448223 * b;
}

test "vector Oklab deltaE2 matches scalar reference" {
    const N = std.simd.suggestVectorLength(u32) orelse 8;
    var pa: [N]u32 = undefined;
    var pb: [N]u32 = undefined;
    for (0..N) |i| {
        const x: u32 = @intCast(i);
        pa[i] = 0xFF000000 | (((x * 37 + 11) & 0xFF) << 16) | (((x * 91 + 7) & 0xFF) << 8) | ((x * 53 + 3) & 0xFF);
        pb[i] = 0xFF000000 | (((x * 29 + 5) & 0xFF) << 16) | (((x * 41 + 13) & 0xFF) << 8) | ((x * 71 + 1) & 0xFF);
    }
    // include alpha variants (premultiply-over-white path)
    if (N >= 4) {
        pa[N - 1] = 0x80808080;
        pb[N - 1] = 0x40404040;
        pa[N - 2] = 0x00000000;
        pb[N - 2] = 0xFF00FF00;
    }
    const d2v = deltaE2V(N, .oklab, pa, pb);
    const d2v_arr: [N]f32 = d2v;
    for (0..N) |i| {
        const want = deltaE2Scalar(pa[i], pb[i]);
        const got = d2v_arr[i];
        const rel = @abs(want - got) / @max(want, 1e-6);
        try std.testing.expect(rel < 0.02 or @abs(want - got) < 1e-5);
    }
}

test "yiq delta bounded by maxDelta2 and zero for identical" {
    const N = std.simd.suggestVectorLength(u32) orelse 8;
    const black: @Vector(N, u32) = @splat(0xFF000000);
    const white: @Vector(N, u32) = @splat(0xFFFFFFFF);
    const d2 = deltaE2YiqV(N, black, white);
    const arr: [N]f32 = d2;
    for (arr) |v| {
        try std.testing.expect(v > 30000 and v <= YIQ_MAX_DELTA2);
    }
    const same = deltaE2YiqV(N, black, black);
    try std.testing.expectEqual(@as(@Vector(N, f32), @splat(0)), same);
}

test "oklab identical pixels have zero delta" {
    const px: @Vector(4, u32) = .{ 0xFF123456, 0x80ABCDEF, 0x00FF00FF, 0xFF000000 };
    const d2 = deltaE2V(4, .oklab, px, px);
    try std.testing.expectEqual(@as(@Vector(4, f32), @splat(0)), d2);
}
