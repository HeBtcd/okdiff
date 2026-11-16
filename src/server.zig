const std = @import("std");
const diff_mod = @import("diff.zig");
const color = @import("color.zig");
const io_mod = @import("io.zig");
const cli = @import("cli.zig");

const Request = struct {
    requestId: i64 = 0,
    command: ?[]const u8 = null,
    base: ?[]const u8 = null,
    comp: ?[]const u8 = null,
    diff: ?[]const u8 = null,
    threshold: ?f64 = null,
    metric: ?[]const u8 = null,
    antialiasing: ?bool = null,
    diffLines: ?bool = null,
    diffCols: ?bool = null,
    diffMask: ?bool = null,
    deltaMap: ?f64 = null,
    deltaBin: ?[]const u8 = null,
    ignoreRegions: ?[]const diff_mod.Region = null,
};

/// JSON-lines server: one request per line on stdin, one response per line on
/// stdout. Responses carry raw measurements — match/differ is the caller's call.
pub fn run(io: std.Io, out: *std.Io.Writer, cfg: *const cli.Config) !void {
    var stdin_buf: [4096]u8 = undefined;
    var stdin_reader = std.Io.File.stdin().reader(io, &stdin_buf);
    const reader = &stdin_reader.interface;

    while (true) {
        const line = reader.takeDelimiter('\n') catch |e| switch (e) {
            error.ReadFailed => break,
            error.StreamTooLong => {
                try out.writeAll("{\"error\":\"request too long\"}\n");
                try out.flush();
                continue;
            },
        } orelse break;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;

        var arena_inst = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena_inst.deinit();
        const arena = arena_inst.allocator();

        const req = std.json.parseFromSliceLeaky(Request, arena, trimmed, .{
            .ignore_unknown_fields = true,
        }) catch {
            try out.writeAll("{\"error\":\"bad json\"}\n");
            try out.flush();
            continue;
        };

        if (req.command) |cmd| {
            if (std.mem.eql(u8, cmd, "close") or std.mem.eql(u8, cmd, "exit")) break;
        }

        const base_path = req.base orelse {
            try respondError(out, req.requestId, "missing base");
            continue;
        };
        const comp_path = req.comp orelse {
            try respondError(out, req.requestId, "missing comp");
            continue;
        };

        const metric: color.Metric = if (req.metric) |m|
            (if (std.mem.eql(u8, m, "yiq")) color.Metric.yiq else color.Metric.oklab)
        else
            cfg.metric;

        var output_mode = cfg.output_mode;
        if (req.diff == null) output_mode = null;
        if (req.diffMask orelse false) output_mode = .mask;
        if (req.deltaMap) |s| output_mode = .{ .delta_map = @floatCast(s) };

        const opts = diff_mod.Options{
            .metric = metric,
            .threshold = if (req.threshold) |t| @floatCast(t) else cfg.threshold,
            .antialiasing = req.antialiasing orelse cfg.antialiasing,
            .diff_pixel = cfg.diff_pixel,
            .aa_pixel = cfg.aa_color,
            .output = output_mode,
            .diff_lines = req.diffLines orelse cfg.diff_lines,
            .diff_cols = req.diffCols orelse cfg.diff_cols,
            .ignore_regions = req.ignoreRegions orelse cfg.ignore.items,
            .delta_dump = req.deltaBin != null,
            .threads = cfg.threads,
        };

        handleRequest(io, out, arena, req, base_path, comp_path, opts, cfg) catch |e| {
            try respondError(out, req.requestId, @errorName(e));
            continue;
        };
    }
    try out.flush();
}

fn handleRequest(
    io: std.Io,
    out: *std.Io.Writer,
    arena: std.mem.Allocator,
    req: Request,
    base_path: []const u8,
    comp_path: []const u8,
    opts: diff_mod.Options,
    cfg: *const cli.Config,
) !void {
    const imgs = io_mod.loadTwoImages(arena, io, base_path, comp_path) catch |e| {
        try respondError(out, req.requestId, @errorName(e));
        return;
    };
    var base = imgs.base;
    var comp = imgs.comp;

    const result = try diff_mod.compare(&base, &comp, opts, arena);

    if (req.diff) |diff_path| {
        if (result.output) |out_img| {
            try io_mod.savePng(arena, io, out_img, diff_path, cfg.png_level);
        }
    }
    if (req.deltaBin) |p| {
        try io_mod.saveDeltaBin(io, result.deltas.?, base.width, base.height, p);
    }

    try out.print(
        "{{\"requestId\":{d},\"base\":{{\"w\":{d},\"h\":{d}}},\"comp\":{{\"w\":{d},\"h\":{d}}},\"identical\":{d},\"nonidentical\":{d}",
        .{ req.requestId, base.width, base.height, comp.width, comp.height, result.identical, result.nonidentical },
    );
    if (result.ignored > 0) try out.print(",\"ignored\":{d},\"ignoredDiff\":{d}", .{ result.ignored, result.ignored_diff });
    if (opts.threshold) |t| try out.print(",\"threshold\":{d},\"overThreshold\":{d}", .{ t, result.over_threshold });
    if (opts.antialiasing) try out.print(",\"aaLike\":{d}", .{result.aa_like});
    if (result.overhang_base > 0) {
        try out.print(",\"overhangBase\":{d},\"overhangBaseOpaque\":{d}", .{ result.overhang_base, result.overhang_base_opaque });
    }
    if (result.overhang_comp > 0) {
        try out.print(",\"overhangComp\":{d},\"overhangCompOpaque\":{d}", .{ result.overhang_comp, result.overhang_comp_opaque });
    }
    if (result.lines.len > 0) {
        try out.writeAll(",\"diffLines\":[");
        for (result.lines, 0..) |l, i| {
            if (i > 0) try out.writeAll(",");
            try out.print("{d}", .{l});
        }
        try out.writeAll("]");
    }
    if (result.cols.len > 0) {
        try out.writeAll(",\"diffCols\":[");
        for (result.cols, 0..) |c, i| {
            if (i > 0) try out.writeAll(",");
            try out.print("{d}", .{c});
        }
        try out.writeAll("]");
    }
    try out.writeAll("}\n");
    try out.flush();
}

fn respondError(out: *std.Io.Writer, id: i64, msg: []const u8) !void {
    try out.print("{{\"requestId\":{d},\"error\":\"{s}\"}}\n", .{ id, msg });
    try out.flush();
}
