const std = @import("std");
const diff = @import("diff.zig");
const color = @import("color.zig");
const flate = std.compress.flate;

pub const OutputMode = diff.OutputMode;

pub const Config = struct {
    a: []const u8 = "",
    b: []const u8 = "",
    diff_out: ?[]const u8 = null,
    diff_dir: ?[]const u8 = null,
    /// null → counted set = every non-identical pixel (no implicit cutoff)
    threshold: ?f32 = null,
    metric: color.Metric = .oklab,
    antialiasing: bool = false,
    aa_color: ?u32 = null,
    diff_pixel: u32 = 0xFF0000FF,
    output_mode: ?OutputMode = .copy,
    json: bool = false,
    diff_lines: bool = false,
    diff_cols: bool = false,
    ignore: std.array_list.Managed(diff.Region),
    /// file mode: output file path; dir mode: directory for <stem>.delta files
    delta_bin: ?[]const u8 = null,
    threads: u32 = 0, // 0 → auto (cpu count)
    server: bool = false,
    png_level: flate.Compress.Options = flate.Compress.Options.fastest,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) Config {
        return .{
            .ignore = std.array_list.Managed(diff.Region).init(allocator),
            .allocator = allocator,
        };
    }
};

pub fn printUsage(w: *std.Io.Writer) !void {
    try w.writeAll(
        \\okdiff — SIMD pixel-measurement tool (Oklab deltaE / YIQ)
        \\reports measurements only; verdicts belong to the caller.
        \\usage:
        \\  okdiff <base.png> <comp.png> [out.png] [options]
        \\  okdiff <dirA> <dirB> --diff-dir <outdir> [options]
        \\
        \\options:
        \\  -t, --threshold <f>     count pixels with delta > t (metric units);
        \\                        omitted → counted set = every differing pixel
        \\      --metric <name>     oklab (default) | yiq (odiff scale)
        \\      --aa                count AA-heuristic pixels separately (aaLike)
        \\      --aa-color <hex>    paint aaLike pixels (e.g. #ffff00)
        \\      --delta-map[=s]     out.png becomes a normalized-delta grayscale map
        \\                        (alpha=0 where no counterpart; s scales intensity)
        \\      --diff-mask         out.png = counted set on transparency
        \\      --diff-overlay <f>  out.png = base faded to white under counted set
        \\      --diff-color <hex>  counted-set pixel color (default #ff0000)
        \\      --no-diff-image     skip producing an output image (count only)
        \\      --output-diff-lines report counted-set line numbers
        \\      --output-diff-cols  report counted-set column numbers
        \\  -i, --ignore <regions>  x1:y1-x2:y2,x3:y3-x4:y4 (excluded domain)
        \\      --delta-bin <path>  raw f32 delta dump: u32 w,h + w*h f32 LE,
        \\                        NaN where unmeasured (file path; dir mode: dir)
        \\      --diff-dir <dir>    directory mode: write one output per pair
        \\  -j, --threads <n>       worker threads (default: cpu count)
        \\      --png-level <1-9>   zlib effort for output image (default 1)
        \\      --json              machine-readable output
        \\      --server            JSON-lines server mode on stdio
        \\  -h, --help              this help
        \\      --version           print version
        \\
        \\exit codes:
        \\  0  measurement completed   2  usage/IO error
        \\  (differing pixels are data, not failure — read the fields)
        \\
    );
}

pub const version = "1.0.0";

fn parseFloatArg(args: []const [:0]const u8, i: *usize, name: []const u8) ?f64 {
    if (i.* >= args.len) return null;
    const arg = args[i.*];
    if (std.mem.startsWith(u8, arg, name) and arg.len > name.len and arg[name.len] == '=') {
        i.* += 1;
        return std.fmt.parseFloat(f64, arg[name.len + 1 ..]) catch null;
    }
    if (std.mem.eql(u8, arg, name)) {
        if (i.* + 1 >= args.len) return null;
        const next = args[i.* + 1];
        if (std.mem.startsWith(u8, next, "-") and next.len > 1 and !std.ascii.isDigit(next[1])) return null;
        i.* += 2;
        return std.fmt.parseFloat(f64, next) catch null;
    }
    return null;
}

fn valueArg(args: []const [:0]const u8, i: *usize, name: []const u8) ?[]const u8 {
    const arg = args[i.*];
    if (std.mem.startsWith(u8, arg, name) and arg.len > name.len and arg[name.len] == '=') {
        i.* += 1;
        return arg[name.len + 1 ..];
    }
    if (std.mem.eql(u8, arg, name)) {
        if (i.* + 1 >= args.len) return null;
        i.* += 2;
        return args[i.* - 1];
    }
    return null;
}

pub fn parseHexColor(s: []const u8) !u32 {
    var str = s;
    if (str.len > 0 and str[0] == '#') str = str[1..];
    if (str.len != 6) return error.InvalidHexColor;
    const r = try std.fmt.parseInt(u8, str[0..2], 16);
    const g = try std.fmt.parseInt(u8, str[2..4], 16);
    const b = try std.fmt.parseInt(u8, str[4..6], 16);
    return (@as(u32, 255) << 24) | (@as(u32, b) << 16) | (@as(u32, g) << 8) | r;
}

fn parseIgnoreRegions(input: []const u8, list: *std.array_list.Managed(diff.Region)) !void {
    var it = std.mem.splitSequence(u8, input, ",");
    while (it.next()) |part| {
        var halves = std.mem.splitSequence(u8, part, "-");
        const a = halves.next() orelse return error.InvalidFormat;
        const b = halves.next() orelse return error.InvalidFormat;
        var ai = std.mem.splitSequence(u8, a, ":");
        var bi = std.mem.splitSequence(u8, b, ":");
        try list.append(.{
            .x1 = try std.fmt.parseInt(u32, ai.next() orelse return error.InvalidFormat, 10),
            .y1 = try std.fmt.parseInt(u32, ai.next() orelse return error.InvalidFormat, 10),
            .x2 = try std.fmt.parseInt(u32, bi.next() orelse return error.InvalidFormat, 10),
            .y2 = try std.fmt.parseInt(u32, bi.next() orelse return error.InvalidFormat, 10),
        });
    }
}

pub const ParseError = error{Usage} || std.mem.Allocator.Error || std.Io.Writer.Error;

pub fn parseArgs(allocator: std.mem.Allocator, args: []const [:0]const u8, err_w: *std.Io.Writer) ParseError!Config {
    var cfg = Config.init(allocator);
    var i: usize = 1;
    var positional: usize = 0;

    while (i < args.len) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            return error.Usage;
        } else if (std.mem.eql(u8, arg, "--version")) {
            try err_w.print("okdiff {s}\n", .{version});
            return error.Usage;
        } else if (parseFloatArg(args, &i, "--threshold") orelse parseFloatArg(args, &i, "-t")) |v| {
            cfg.threshold = @floatCast(v);
            continue;
        } else if (std.mem.eql(u8, arg, "--delta-map")) {
            cfg.output_mode = .{ .delta_map = 1.0 };
        } else if (std.mem.startsWith(u8, arg, "--delta-map=")) {
            const v = std.fmt.parseFloat(f32, arg["--delta-map=".len..]) catch {
                try err_w.print("error: bad --delta-map scale '{s}'\n", .{arg});
                return error.Usage;
            };
            cfg.output_mode = .{ .delta_map = v };
        } else if (valueArg(args, &i, "--metric")) |v| {
            if (std.mem.eql(u8, v, "oklab")) {
                cfg.metric = .oklab;
            } else if (std.mem.eql(u8, v, "yiq")) {
                cfg.metric = .yiq;
            } else {
                try err_w.print("error: unknown metric '{s}'\n", .{v});
                return error.Usage;
            }
            continue;
        } else if (std.mem.eql(u8, arg, "--aa") or std.mem.eql(u8, arg, "--antialiasing")) {
            cfg.antialiasing = true;
        } else if (valueArg(args, &i, "--aa-color")) |v| {
            cfg.aa_color = parseHexColor(v) catch {
                try err_w.print("error: bad --aa-color '{s}'\n", .{v});
                return error.Usage;
            };
            continue;
        } else if (std.mem.eql(u8, arg, "--diff-mask")) {
            cfg.output_mode = .mask;
        } else if (parseFloatArg(args, &i, "--diff-overlay")) |v| {
            cfg.output_mode = .{ .overlay = @floatCast(v) };
            continue;
        } else if (std.mem.eql(u8, arg, "--diff-overlay")) {
            cfg.output_mode = .{ .overlay = 0.5 };
        } else if (valueArg(args, &i, "--diff-color")) |v| {
            cfg.diff_pixel = parseHexColor(v) catch {
                try err_w.print("error: bad --diff-color '{s}'\n", .{v});
                return error.Usage;
            };
            continue;
        } else if (std.mem.eql(u8, arg, "--no-diff-image")) {
            cfg.output_mode = null;
        } else if (std.mem.eql(u8, arg, "--output-diff-lines")) {
            cfg.diff_lines = true;
        } else if (std.mem.eql(u8, arg, "--output-diff-cols")) {
            cfg.diff_cols = true;
        } else if (valueArg(args, &i, "--ignore") orelse valueArg(args, &i, "-i")) |v| {
            parseIgnoreRegions(v, &cfg.ignore) catch {
                try err_w.print("error: bad --ignore regions '{s}'\n", .{v});
                return error.Usage;
            };
            continue;
        } else if (valueArg(args, &i, "--delta-bin")) |v| {
            cfg.delta_bin = v;
            continue;
        } else if (valueArg(args, &i, "--diff-dir")) |v| {
            cfg.diff_dir = v;
            continue;
        } else if (valueArg(args, &i, "--threads") orelse valueArg(args, &i, "-j")) |v| {
            cfg.threads = std.fmt.parseInt(u32, v, 10) catch {
                try err_w.print("error: bad --threads '{s}'\n", .{v});
                return error.Usage;
            };
            continue;
        } else if (valueArg(args, &i, "--png-level")) |v| {
            const n = std.fmt.parseInt(u4, v, 10) catch {
                try err_w.print("error: bad --png-level '{s}'\n", .{v});
                return error.Usage;
            };
            cfg.png_level = switch (n) {
                1 => .level_1,
                2 => .level_2,
                3 => .level_3,
                4 => .level_4,
                5 => .level_5,
                6 => .level_6,
                7 => .level_7,
                8 => .level_8,
                9 => .level_9,
                else => {
                    try err_w.print("error: --png-level must be 1-9\n", .{});
                    return error.Usage;
                },
            };
            continue;
        } else if (std.mem.eql(u8, arg, "--json")) {
            cfg.json = true;
        } else if (std.mem.eql(u8, arg, "--server")) {
            cfg.server = true;
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            switch (positional) {
                0 => cfg.a = try allocator.dupe(u8, arg),
                1 => cfg.b = try allocator.dupe(u8, arg),
                2 => cfg.diff_out = try allocator.dupe(u8, arg),
                else => {
                    try err_w.print("error: too many positional arguments\n", .{});
                    return error.Usage;
                },
            }
            positional += 1;
        } else {
            try err_w.print("error: unknown option '{s}'\n", .{arg});
            return error.Usage;
        }
        i += 1;
    }

    if (!cfg.server and positional < 2) {
        try err_w.writeAll("error: two inputs required\n");
        return error.Usage;
    }
    return cfg;
}
