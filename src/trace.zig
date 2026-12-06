const std = @import("std");
const Image = @import("image.zig").Image;
const color = @import("color.zig");
const diff = @import("diff.zig");
const io_mod = @import("io.zig");

pub const Options = struct {
    metric: color.Metric = .oklab,
    threshold: f32 = 0.004,
    decay: f32 = 0.90,
    gain: f32 = 4.0,
    min_reversals: u16 = 2,
    bg_dim: f32 = 0.25,
    crop: ?diff.Region = null,
    output: bool = true,
    delta_dump: bool = false,
};

pub const Result = struct {
    frames: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    active_pixels: u64 = 0,
    reversal_pixels: u64 = 0,
    max_reversals: u16 = 0,
    max_energy: f32 = 0,
    mean_energy: f64 = 0,
    output: ?Image = null,
    energies: ?[]f32 = null,
};

fn toMetricChannelsV(comptime N: usize, metric: color.Metric, px: @Vector(N, u32)) [3]@Vector(N, f32) {
    switch (metric) {
        .oklab => return color.toLabV(N, px),
        .yiq => {
            const bmask: @Vector(N, u32) = @splat(0xFF);
            const white: @Vector(N, f32) = @splat(255.0);
            const y, const i, const q = color.yiqOf(N, px, bmask, white);
            const sy: @Vector(N, f32) = @splat(@sqrt(0.5053 / color.YIQ_MAX_DELTA2));
            const si: @Vector(N, f32) = @splat(@sqrt(0.299 / color.YIQ_MAX_DELTA2));
            const sq: @Vector(N, f32) = @splat(@sqrt(0.1957 / color.YIQ_MAX_DELTA2));
            return .{ y * sy, i * si, q * sq };
        },
    }
}

fn loadFrame(
    scratch: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    crop_region: ?diff.Region,
) !Image {
    const raw = try io_mod.loadImage(scratch, io, path);
    if (raw.width == 0 or raw.height == 0) return error.EmptyImage;
    if (crop_region) |r| {
        if (r.x1 > r.x2 or r.y1 > r.y2) return error.InvalidRegion;
        if (r.x2 >= raw.width or r.y2 >= raw.height) return error.CropOutOfBounds;
        const cropped = try diff.cropImage(&raw, r, scratch);
        raw.deinit(scratch);
        return cropped;
    }
    return raw;
}

fn lerpU8(a: f32, b: f32, t: f32) u32 {
    const v = a + (b - a) * t;
    return @intFromFloat(std.math.clamp(v, @as(f32, 0.0), @as(f32, 255.0)));
}

fn rampColor(t_raw: f32) struct { r: f32, g: f32, b: f32 } {
    const t = std.math.clamp(t_raw, @as(f32, 0.0), @as(f32, 1.0));
    // 0.0: cyan (#38bdf8 = 56, 189, 248) -> 0.5: amber (#facc15 = 250, 204, 21) -> 1.0: warm-white (#fff7ed = 255, 247, 237)
    if (t <= 0.5) {
        const u = t * 2.0;
        return .{
            .r = 56.0 + (250.0 - 56.0) * u,
            .g = 189.0 + (204.0 - 189.0) * u,
            .b = 248.0 + (21.0 - 248.0) * u,
        };
    }
    const u = (t - 0.5) * 2.0;
    return .{
        .r = 250.0 + (255.0 - 250.0) * u,
        .g = 204.0 + (247.0 - 204.0) * u,
        .b = 21.0 + (237.0 - 21.0) * u,
    };
}

pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    paths: []const []const u8,
    options: Options,
) !Result {
    if (paths.len < 2) return error.TooFewFrames;

    var scratch_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch_arena.deinit();

    const first = try loadFrame(scratch_arena.allocator(), io, paths[0], options.crop);
    const w = first.width;
    const h = first.height;
    const len = first.len;

    const prev_c0 = try allocator.alloc(f32, len);
    defer allocator.free(prev_c0);
    const prev_c1 = try allocator.alloc(f32, len);
    defer allocator.free(prev_c1);
    const prev_c2 = try allocator.alloc(f32, len);
    defer allocator.free(prev_c2);

    const mean_c0 = try allocator.alloc(f32, len);
    defer allocator.free(mean_c0);
    const mean_c1 = try allocator.alloc(f32, len);
    defer allocator.free(mean_c1);
    const mean_c2 = try allocator.alloc(f32, len);
    defer allocator.free(mean_c2);

    const prev_d0 = try allocator.alloc(f32, len);
    defer allocator.free(prev_d0);
    const prev_d1 = try allocator.alloc(f32, len);
    defer allocator.free(prev_d1);
    const prev_d2 = try allocator.alloc(f32, len);
    defer allocator.free(prev_d2);
    const prev_step_mag = try allocator.alloc(f32, len);
    defer allocator.free(prev_step_mag);

    const energy = try allocator.alloc(f32, len);
    errdefer allocator.free(energy);
    const peak_mag = try allocator.alloc(f32, len);
    defer allocator.free(peak_mag);
    const peak_t = try allocator.alloc(f32, len);
    defer allocator.free(peak_t);
    const reversals = try allocator.alloc(u16, len);
    defer allocator.free(reversals);

    @memset(prev_d0, 0);
    @memset(prev_d1, 0);
    @memset(prev_d2, 0);
    @memset(prev_step_mag, 0);
    @memset(energy, 0);
    @memset(peak_mag, 0);
    @memset(peak_t, 0);
    @memset(reversals, 0);

    const last_px = if (options.output) try allocator.alloc(u32, len) else null;
    errdefer if (last_px) |lp| allocator.free(lp);

    const V = std.simd.suggestVectorLength(u32) orelse 4;
    const simd_end = (len / V) * V;

    // Initialize from frame 0
    {
        var i: usize = 0;
        while (i < simd_end) : (i += V) {
            const px: @Vector(V, u32) = first.data[i..][0..V].*;
            const ch = toMetricChannelsV(V, options.metric, px);
            prev_c0[i..][0..V].* = ch[0];
            prev_c1[i..][0..V].* = ch[1];
            prev_c2[i..][0..V].* = ch[2];
            mean_c0[i..][0..V].* = ch[0];
            mean_c1[i..][0..V].* = ch[1];
            mean_c2[i..][0..V].* = ch[2];
        }
        while (i < len) : (i += 1) {
            const ch = toMetricChannelsV(1, options.metric, @Vector(1, u32){first.data[i]});
            prev_c0[i] = ch[0][0];
            prev_c1[i] = ch[1][0];
            prev_c2[i] = ch[2][0];
            mean_c0[i] = ch[0][0];
            mean_c1[i] = ch[1][0];
            mean_c2[i] = ch[2][0];
        }
    }

    const thr_v: @Vector(V, f32) = @splat(options.threshold);
    const decay_v: @Vector(V, f32) = @splat(options.decay);
    const ema_old: @Vector(V, f32) = @splat(0.92);
    const ema_new: @Vector(V, f32) = @splat(0.08);
    const zero_f: @Vector(V, f32) = @splat(0.0);
    const frames_denom: f32 = @floatFromInt(paths.len - 1);

    for (paths[1..], 1..) |path, t_idx| {
        _ = scratch_arena.reset(.retain_capacity);
        const frame = try loadFrame(scratch_arena.allocator(), io, path, options.crop);
        if (frame.width != w or frame.height != h) return error.DimensionMismatch;

        if (t_idx == paths.len - 1) {
            if (last_px) |lp| @memcpy(lp, frame.slice());
        }

        const t_norm: f32 = @as(f32, @floatFromInt(t_idx)) / frames_denom;
        const t_norm_v: @Vector(V, f32) = @splat(t_norm);

        var i: usize = 0;
        while (i < simd_end) : (i += V) {
            const px: @Vector(V, u32) = frame.data[i..][0..V].*;
            const ch = toMetricChannelsV(V, options.metric, px);

            const pc0: @Vector(V, f32) = prev_c0[i..][0..V].*;
            const pc1: @Vector(V, f32) = prev_c1[i..][0..V].*;
            const pc2: @Vector(V, f32) = prev_c2[i..][0..V].*;

            const d0 = ch[0] - pc0;
            const d1 = ch[1] - pc1;
            const d2 = ch[2] - pc2;
            const step_mag = @sqrt(d0 * d0 + d1 * d1 + d2 * d2);

            const mc0 = mean_c0[i..][0..V].* * ema_old + ch[0] * ema_new;
            const mc1 = mean_c1[i..][0..V].* * ema_old + ch[1] * ema_new;
            const mc2 = mean_c2[i..][0..V].* * ema_old + ch[2] * ema_new;
            mean_c0[i..][0..V].* = mc0;
            mean_c1[i..][0..V].* = mc1;
            mean_c2[i..][0..V].* = mc2;

            const b0 = ch[0] - mc0;
            const b1 = ch[1] - mc1;
            const b2 = ch[2] - mc2;
            const bg_mag = @sqrt(b0 * b0 + b1 * b1 + b2 * b2);

            const sig = @max(step_mag, bg_mag);
            const active = sig > thr_v;
            const decayed = energy[i..][0..V].* * decay_v;
            energy[i..][0..V].* = @select(f32, active, decayed + sig, decayed);

            const pmag: @Vector(V, f32) = peak_mag[i..][0..V].*;
            const is_peak = active & (sig >= pmag);
            peak_mag[i..][0..V].* = @select(f32, is_peak, sig, pmag);
            peak_t[i..][0..V].* = @select(f32, is_peak, t_norm_v, peak_t[i..][0..V].*);

            const step_active = step_mag > thr_v;
            if (@reduce(.Or, step_active)) {
                const pd0: @Vector(V, f32) = prev_d0[i..][0..V].*;
                const pd1: @Vector(V, f32) = prev_d1[i..][0..V].*;
                const pd2: @Vector(V, f32) = prev_d2[i..][0..V].*;
                const pm: @Vector(V, f32) = prev_step_mag[i..][0..V].*;
                const dot = d0 * pd0 + d1 * pd1 + d2 * pd2;
                const rev = step_active & (pm > thr_v) & (dot < zero_f);

                if (@reduce(.Or, rev)) {
                    const rev_arr: [V]bool = rev;
                    for (0..V) |lane| {
                        if (rev_arr[lane]) reversals[i + lane] +|= 1;
                    }
                }

                prev_d0[i..][0..V].* = @select(f32, step_active, d0, pd0);
                prev_d1[i..][0..V].* = @select(f32, step_active, d1, pd1);
                prev_d2[i..][0..V].* = @select(f32, step_active, d2, pd2);
                prev_step_mag[i..][0..V].* = @select(f32, step_active, step_mag, pm);
            }

            prev_c0[i..][0..V].* = ch[0];
            prev_c1[i..][0..V].* = ch[1];
            prev_c2[i..][0..V].* = ch[2];
        }

        while (i < len) : (i += 1) {
            const ch = toMetricChannelsV(1, options.metric, @Vector(1, u32){frame.data[i]});
            const c0 = ch[0][0];
            const c1 = ch[1][0];
            const c2 = ch[2][0];
            const d0 = c0 - prev_c0[i];
            const d1 = c1 - prev_c1[i];
            const d2 = c2 - prev_c2[i];
            const step_mag = @sqrt(d0 * d0 + d1 * d1 + d2 * d2);

            mean_c0[i] = mean_c0[i] * 0.92 + c0 * 0.08;
            mean_c1[i] = mean_c1[i] * 0.92 + c1 * 0.08;
            mean_c2[i] = mean_c2[i] * 0.92 + c2 * 0.08;
            const b0 = c0 - mean_c0[i];
            const b1 = c1 - mean_c1[i];
            const b2 = c2 - mean_c2[i];
            const bg_mag = @sqrt(b0 * b0 + b1 * b1 + b2 * b2);

            const sig = @max(step_mag, bg_mag);
            const decayed = energy[i] * options.decay;
            if (sig > options.threshold) {
                energy[i] = decayed + sig;
                if (sig >= peak_mag[i]) {
                    peak_mag[i] = sig;
                    peak_t[i] = t_norm;
                }
            } else {
                energy[i] = decayed;
            }
            if (step_mag > options.threshold) {
                if (prev_step_mag[i] > options.threshold) {
                    const dot = d0 * prev_d0[i] + d1 * prev_d1[i] + d2 * prev_d2[i];
                    if (dot < 0.0) reversals[i] +|= 1;
                }
                prev_d0[i] = d0;
                prev_d1[i] = d1;
                prev_d2[i] = d2;
                prev_step_mag[i] = step_mag;
            }
            prev_c0[i] = c0;
            prev_c1[i] = c1;
            prev_c2[i] = c2;
        }
    }

    var res = Result{
        .frames = @intCast(paths.len),
        .width = w,
        .height = h,
    };

    var sum_energy: f64 = 0.0;
    for (0..len) |i| {
        const e = energy[i];
        const r = reversals[i];
        if (e > 0.0) {
            res.active_pixels += 1;
            sum_energy += e;
            if (e > res.max_energy) res.max_energy = e;
        }
        if (r >= options.min_reversals) res.reversal_pixels += 1;
        if (r > res.max_reversals) res.max_reversals = r;

        if (last_px) |lp| {
            const base_px = lp[i];
            const br: f32 = @floatFromInt(base_px & 0xFF);
            const bg: f32 = @floatFromInt((base_px >> 8) & 0xFF);
            const bb: f32 = @floatFromInt((base_px >> 16) & 0xFF);
            const ba: f32 = @floatFromInt(base_px >> 24);
            const alpha_src = ba * (1.0 / 255.0);
            const lum = (0.299 * (255.0 + (br - 255.0) * alpha_src) +
                0.587 * (255.0 + (bg - 255.0) * alpha_src) +
                0.114 * (255.0 + (bb - 255.0) * alpha_src)) * options.bg_dim;

            if (e > 0.0) {
                const intensity = std.math.clamp(e * options.gain, @as(f32, 0.0), @as(f32, 1.0));
                if (r >= options.min_reversals) {
                    const rr = lerpU8(lum, 239.0, intensity);
                    const rg = lerpU8(lum, 68.0, intensity);
                    const rb = lerpU8(lum, 68.0, intensity);
                    lp[i] = 0xFF000000 | (rb << 16) | (rg << 8) | rr;
                } else {
                    const col = rampColor(peak_t[i]);
                    const rr = lerpU8(lum, col.r, intensity);
                    const rg = lerpU8(lum, col.g, intensity);
                    const rb = lerpU8(lum, col.b, intensity);
                    lp[i] = 0xFF000000 | (rb << 16) | (rg << 8) | rr;
                }
            } else {
                const g_u = lerpU8(lum, lum, 0.0);
                lp[i] = 0xFF000000 | (g_u << 16) | (g_u << 8) | g_u;
            }
        }
    }
    res.mean_energy = if (len > 0) sum_energy / @as(f64, @floatFromInt(len)) else 0.0;

    if (last_px) |lp| {
        res.output = .{ .data = lp.ptr, .len = lp.len, .width = w, .height = h };
    }
    if (options.delta_dump) {
        res.energies = energy;
    } else {
        allocator.free(energy);
    }

    return res;
}
