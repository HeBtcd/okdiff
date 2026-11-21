const std = @import("std");
const cli = @import("cli.zig");
const diff_mod = @import("diff.zig");
const io_mod = @import("io.zig");
const server = @import("server.zig");
const Image = @import("image.zig").Image;

const PairReport = struct {
    stem: []const u8 = "",
    base_w: u32 = 0,
    base_h: u32 = 0,
    comp_w: u32 = 0,
    comp_h: u32 = 0,
    identical: u64 = 0,
    nonidentical: u64 = 0,
    ignored: u64 = 0,
    ignored_diff: u64 = 0,
    over_threshold: u64 = 0,
    aa_like: u64 = 0,
    overhang_base: u64 = 0,
    overhang_base_opaque: u64 = 0,
    overhang_comp: u64 = 0,
    overhang_comp_opaque: u64 = 0,
    lines: []const u32 = &.{},
    cols: []const u32 = &.{},
    err: ?anyerror = null,
};

fn comparePair(
    allocator: std.mem.Allocator,
    io: std.Io,
    path_a: []const u8,
    path_b: []const u8,
    diff_out: ?[]const u8,
    delta_path: ?[]const u8,
    cfg: *const cli.Config,
) PairReport {
    var rep = PairReport{};
    const imgs = io_mod.loadTwoImages(allocator, io, path_a, path_b) catch |e| {
        rep.err = e;
        return rep;
    };
    var base = imgs.base;
    var comp = imgs.comp;

    const opts = diff_mod.Options{
        .metric = cfg.metric,
        .threshold = cfg.threshold,
        .antialiasing = cfg.antialiasing,
        .diff_pixel = cfg.diff_pixel,
        .aa_pixel = cfg.aa_color,
        .output = if (diff_out != null) cfg.output_mode else null,
        .diff_lines = cfg.diff_lines,
        .diff_cols = cfg.diff_cols,
        .ignore_regions = cfg.ignore.items,
        .delta_dump = delta_path != null,
        .threads = cfg.threads,
    };

    const result = diff_mod.compare(&base, &comp, opts, allocator) catch |e| {
        rep.err = e;
        return rep;
    };

    rep.base_w = base.width;
    rep.base_h = base.height;
    rep.comp_w = comp.width;
    rep.comp_h = comp.height;
    rep.identical = result.identical;
    rep.nonidentical = result.nonidentical;
    rep.ignored = result.ignored;
    rep.ignored_diff = result.ignored_diff;
    rep.over_threshold = result.over_threshold;
    rep.aa_like = result.aa_like;
    rep.overhang_base = result.overhang_base;
    rep.overhang_base_opaque = result.overhang_base_opaque;
    rep.overhang_comp = result.overhang_comp;
    rep.overhang_comp_opaque = result.overhang_comp_opaque;
    rep.lines = result.lines;
    rep.cols = result.cols;

    if (diff_out) |p| {
        if (result.output) |out_img| {
            io_mod.savePng(allocator, io, out_img, p, cfg.png_level) catch |e| {
                rep.err = e;
                return rep;
            };
        }
    }
    if (delta_path) |p| {
        io_mod.saveDeltaBin(io, result.deltas.?, base.width, base.height, p) catch |e| {
            rep.err = e;
            return rep;
        };
    }
    return rep;
}

fn printReportText(out: *std.Io.Writer, rep: *const PairReport, show_stem: bool, cfg: *const cli.Config) !void {
    if (rep.err) |e| {
        try out.print("error {s}{s}\n", .{ if (show_stem) rep.stem else "", @errorName(e) });
        return;
    }
    try out.print("{s} base={d}x{d} comp={d}x{d} identical={d} nonidentical={d}", .{
        rep.stem, rep.base_w, rep.base_h, rep.comp_w, rep.comp_h, rep.identical, rep.nonidentical,
    });
    if (rep.ignored > 0) try out.print(" ignored={d}({d}diff)", .{ rep.ignored, rep.ignored_diff });
    if (cfg.threshold) |t| try out.print(" overThreshold(t={d})={d}", .{ t, rep.over_threshold });
    if (cfg.antialiasing) try out.print(" aaLike={d}", .{rep.aa_like});
    if (rep.overhang_base > 0) try out.print(" overhangBase={d}({d}opaque)", .{ rep.overhang_base, rep.overhang_base_opaque });
    if (rep.overhang_comp > 0) try out.print(" overhangComp={d}({d}opaque)", .{ rep.overhang_comp, rep.overhang_comp_opaque });
    try out.writeAll("\n");
    if (rep.lines.len > 0) {
        try out.writeAll("       lines: ");
        for (rep.lines, 0..) |l, i| try out.print("{s}{d}", .{ if (i > 0) ", " else "", l });
        try out.writeAll("\n");
    }
    if (rep.cols.len > 0) {
        try out.writeAll("       cols: ");
        for (rep.cols, 0..) |c, i| try out.print("{s}{d}", .{ if (i > 0) ", " else "", c });
        try out.writeAll("\n");
    }
}

fn writeJsonStr(out: *std.Io.Writer, s: []const u8) !void {
    try out.writeAll("\"");
    for (s) |c| switch (c) {
        '"' => try out.writeAll("\\\""),
        '\\' => try out.writeAll("\\\\"),
        '\n' => try out.writeAll("\\n"),
        '\r' => try out.writeAll("\\r"),
        '\t' => try out.writeAll("\\t"),
        else => if (c < 0x20) try out.print("\\u{x:0>4}", .{c}) else try out.writeAll(&.{c}),
    };
    try out.writeAll("\"");
}

fn printReportJson(out: *std.Io.Writer, rep: *const PairReport, last: bool, cfg: *const cli.Config) !void {
    if (rep.err) |e| {
        try out.writeAll("{\"stem\":");
        try writeJsonStr(out, rep.stem);
        try out.writeAll(",\"error\":");
        try writeJsonStr(out, @errorName(e));
        try out.print("}}{s}", .{if (last) "" else ","});
        return;
    }
    try out.writeAll("{\"stem\":");
    try writeJsonStr(out, rep.stem);
    try out.print(
        ",\"base\":{{\"w\":{d},\"h\":{d}}},\"comp\":{{\"w\":{d},\"h\":{d}}},\"identical\":{d},\"nonidentical\":{d}",
        .{ rep.base_w, rep.base_h, rep.comp_w, rep.comp_h, rep.identical, rep.nonidentical },
    );
    if (rep.ignored > 0) try out.print(",\"ignored\":{d},\"ignoredDiff\":{d}", .{ rep.ignored, rep.ignored_diff });
    if (cfg.threshold) |t| try out.print(",\"threshold\":{d},\"overThreshold\":{d}", .{ t, rep.over_threshold });
    if (cfg.antialiasing) try out.print(",\"aaLike\":{d}", .{rep.aa_like});
    if (rep.overhang_base > 0) {
        try out.print(",\"overhangBase\":{d},\"overhangBaseOpaque\":{d}", .{ rep.overhang_base, rep.overhang_base_opaque });
    }
    if (rep.overhang_comp > 0) {
        try out.print(",\"overhangComp\":{d},\"overhangCompOpaque\":{d}", .{ rep.overhang_comp, rep.overhang_comp_opaque });
    }
    if (rep.lines.len > 0) {
        try out.writeAll(",\"diffLines\":[");
        for (rep.lines, 0..) |l, i| try out.print("{s}{d}", .{ if (i > 0) "," else "", l });
        try out.writeAll("]");
    }
    if (rep.cols.len > 0) {
        try out.writeAll(",\"diffCols\":[");
        for (rep.cols, 0..) |c, i| try out.print("{s}{d}", .{ if (i > 0) "," else "", c });
        try out.writeAll("]");
    }
    try out.print("}}{s}", .{if (last) "" else ","});
}

fn isDirectory(io: std.Io, path: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return stat.kind == .directory;
}

fn collectPngs(allocator: std.mem.Allocator, io: std.Io, dir_path: []const u8, map: *std.StringHashMap([]const u8)) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const name = entry.name;
        if (name.len > 4 and std.ascii.eqlIgnoreCase(name[name.len - 4 ..], ".png")) {
            const stem = try allocator.dupe(u8, name[0 .. name.len - 4]);
            const full = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, name });
            try map.put(stem, full);
        }
    }
}

fn dirMode(
    allocator: std.mem.Allocator,
    io: std.Io,
    out: *std.Io.Writer,
    cfg: *const cli.Config,
) !u8 {
    var map_a = std.StringHashMap([]const u8).init(allocator);
    var map_b = std.StringHashMap([]const u8).init(allocator);
    try collectPngs(allocator, io, cfg.a, &map_a);
    try collectPngs(allocator, io, cfg.b, &map_b);

    var stems = std.array_list.Managed([]const u8).init(allocator);
    var it = map_a.iterator();
    while (it.next()) |e| {
        if (map_b.contains(e.key_ptr.*)) try stems.append(e.key_ptr.*);
    }
    std.mem.sort([]const u8, stems.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);

    var only_a = std.array_list.Managed([]const u8).init(allocator);
    var only_b = std.array_list.Managed([]const u8).init(allocator);
    var orphan_it = map_a.iterator();
    while (orphan_it.next()) |e| {
        if (!map_b.contains(e.key_ptr.*)) try only_a.append(e.key_ptr.*);
    }
    orphan_it = map_b.iterator();
    while (orphan_it.next()) |e| {
        if (!map_a.contains(e.key_ptr.*)) try only_b.append(e.key_ptr.*);
    }
    std.mem.sort([]const u8, only_a.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    std.mem.sort([]const u8, only_b.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);

    if (cfg.diff_dir) |dd| {
        try std.Io.Dir.cwd().createDirPath(io, dd);
    }
    if (cfg.delta_bin) |dd| {
        try std.Io.Dir.cwd().createDirPath(io, dd);
    }

    const n_pairs = stems.items.len;
    const reports = try allocator.alloc(PairReport, n_pairs);
    for (reports) |*r| r.* = .{};

    var next_idx = std.atomic.Value(usize).init(0);
    const n_workers: usize = @max(1, @min(@as(usize, cfg.threads), @max(n_pairs, 1)));

    const Worker = struct {
        fn run(
            _: std.mem.Allocator,
            io_: std.Io,
            cfg_: *const cli.Config,
            map_a_: *std.StringHashMap([]const u8),
            map_b_: *std.StringHashMap([]const u8),
            stems_: [][]const u8,
            reports_: []PairReport,
            next: *std.atomic.Value(usize),
        ) void {
            var task_arena_inst = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer task_arena_inst.deinit();
            while (true) {
                const i = next.fetchAdd(1, .acq_rel);
                if (i >= stems_.len) return;
                _ = task_arena_inst.reset(.retain_capacity);
                const arena = task_arena_inst.allocator();
                const stem = stems_[i];
                const path_a = map_a_.get(stem).?;
                const path_b = map_b_.get(stem).?;
                var diff_path: ?[]const u8 = null;
                if (cfg_.diff_dir) |dd| {
                    diff_path = std.fmt.allocPrint(arena, "{s}/{s}.png", .{ dd, stem }) catch null;
                }
                var delta_path: ?[]const u8 = null;
                if (cfg_.delta_bin) |dd| {
                    delta_path = std.fmt.allocPrint(arena, "{s}/{s}.delta", .{ dd, stem }) catch null;
                }
                var pair_cfg = cfg_.*;
                pair_cfg.threads = 1;
                var rep = comparePair(arena, io_, path_a, path_b, diff_path, delta_path, &pair_cfg);
                rep.stem = stem;
                reports_[i] = rep;
            }
        }
    };

    if (n_workers <= 1) {
        Worker.run(allocator, io, cfg, &map_a, &map_b, stems.items, reports, &next_idx);
    } else {
        const threads = try allocator.alloc(std.Thread, n_workers);
        var spawned: usize = 0;
        for (0..n_workers) |w| {
            if (std.Thread.spawn(.{}, Worker.run, .{
                allocator, io, cfg, &map_a, &map_b, stems.items, reports, &next_idx,
            })) |t| {
                threads[w] = t;
                spawned += 1;
            } else |_| break;
        }
        if (spawned == 0) {
            Worker.run(allocator, io, cfg, &map_a, &map_b, stems.items, reports, &next_idx);
        } else {
            for (threads[0..spawned]) |t| t.join();
        }
    }

    if (cfg.json) {
        try out.writeAll("{\"pairs\":[");
        for (reports, 0..) |*rep, i| {
            try printReportJson(out, rep, i == reports.len - 1, cfg);
        }
        try out.writeAll("]");
        if (only_a.items.len > 0) {
            try out.writeAll(",\"onlyInA\":[");
            for (only_a.items, 0..) |s, i| {
                if (i > 0) try out.writeAll(",");
                try writeJsonStr(out, s);
            }
            try out.writeAll("]");
        }
        if (only_b.items.len > 0) {
            try out.writeAll(",\"onlyInB\":[");
            for (only_b.items, 0..) |s, i| {
                if (i > 0) try out.writeAll(",");
                try writeJsonStr(out, s);
            }
            try out.writeAll("]");
        }
        try out.writeAll("}\n");
    } else {
        for (only_a.items) |s| try out.print("only-in-a {s}\n", .{s});
        for (only_b.items) |s| try out.print("only-in-b {s}\n", .{s});
        for (reports) |*rep| {
            try printReportText(out, rep, true, cfg);
        }
    }

    return 0;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();

    var stdout_buf: [8192]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_w.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_w = std.Io.File.stderr().writer(io, &stderr_buf);
    const err_w = &stderr_w.interface;

    const argv = init.minimal.args.toSlice(arena) catch {
        std.process.exit(2);
    };

    for (argv[1..]) |a| {
        if (std.mem.eql(u8, a, "--version")) {
            try out.print("okdiff {s}\n", .{cli.version});
            try out.flush();
            std.process.exit(0);
        }
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            try cli.printUsage(out);
            try out.flush();
            std.process.exit(0);
        }
    }

    var cfg = cli.parseArgs(arena, argv, err_w) catch |e| {
        try cli.printUsage(err_w);
        try err_w.flush();
        if (e == error.OutOfMemory) return e;
        std.process.exit(2);
    };
    try err_w.flush();

    if (cfg.threads == 0) {
        cfg.threads = @intCast(std.Thread.getCpuCount() catch 1);
    }

    if (cfg.server) {
        try server.run(io, out, &cfg);
        try out.flush();
        return;
    }

    const a_dir = isDirectory(io, cfg.a);
    const b_dir = isDirectory(io, cfg.b);
    if (a_dir != b_dir) {
        try out.writeAll("error: both inputs must be files or both directories\n");
        try out.flush();
        std.process.exit(2);
    }

    var code: u8 = 0;
    if (a_dir) {
        code = try dirMode(arena, io, out, &cfg);
    } else {
        var rep = comparePair(arena, io, cfg.a, cfg.b, cfg.diff_out, cfg.delta_bin, &cfg);
        rep.stem = cfg.a;
        if (rep.err) |e| {
            try out.print("error: {s}\n", .{@errorName(e)});
            try out.flush();
            std.process.exit(2);
        }
        if (cfg.json) {
            try printReportJson(out, &rep, true, &cfg);
            try out.writeAll("\n");
        } else {
            try printReportText(out, &rep, false, &cfg);
        }
    }

    try out.flush();
    std.process.exit(code);
}

test {
    _ = @import("color.zig");
    _ = @import("diff.zig");
    _ = @import("png.zig");
}

test "writeJsonStr escapes backslashes and quotes" {
    const alloc = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    try writeJsonStr(&aw.writer, "C:\\a\\b\"c\n");
    try std.testing.expectEqualStrings("\"C:\\\\a\\\\b\\\"c\\n\"", aw.written());
}
