const std = @import("std");
const Io = std.Io;
const codec = @import("image_codec/root.zig");
const ops = @import("img_ops.zig");

const usage =
    \\Usage
    \\  burin img info <file> [--json]
    \\  burin img crop <in> <out> (--x N --y N --w N --h N | --aspect W:H)
    \\  burin img resize <in> <out> --w N --h N
    \\  burin img diff <a> <b> [--grid WxH] [--threshold PCT] [--out heatmap.png] [--json]
    \\  burin img sheet <out> --cols N [--pad N] <inputs...>
    \\
    \\Reads PNG and baseline JPEG. Writes PNG. Diff measures B minus A in linear
    \\light and lists cells exceeding 3% by default (up to 4x4 without --grid).
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    const cli: Cli = .{ .io = init.io, .dir = .cwd(), .allocator = init.gpa, .out = &stdout.interface };
    cli.run(argv[1..]) catch |err| {
        std.debug.print("burin img: {s}\n", .{@errorName(err)});
        if (err == error.InvalidArguments) std.debug.print("{s}", .{usage});
        return 1;
    };
    try stdout.interface.flush();
    return 0;
}

const Args = []const []const u8;
const Command = enum { info, crop, resize, diff, sheet };
const Flag = enum { json, x, y, w, h, aspect, grid, threshold, out, cols, pad };
const Flags = std.enums.EnumMap(Flag, []const u8);

fn parseFlags(tail: *Args, allowed: std.enums.EnumSet(Flag)) !Flags {
    var flags: Flags = .empty;
    while (tail.len > 0 and std.mem.startsWith(u8, tail.*[0], "--")) {
        const flag = std.meta.stringToEnum(Flag, tail.*[0][2..]) orelse return error.InvalidArguments;
        if (!allowed.contains(flag) or flags.contains(flag)) return error.InvalidArguments;
        tail.* = tail.*[1..];
        if (flag == .json) {
            flags.put(flag, "");
        } else {
            if (tail.len == 0 or std.mem.startsWith(u8, tail.*[0], "--")) return error.InvalidArguments;
            flags.put(flag, tail.*[0]);
            tail.* = tail.*[1..];
        }
    }
    return flags;
}

fn number(value: ?[]const u8) !u32 {
    return std.fmt.parseInt(u32, value orelse return error.InvalidArguments, 10) catch return error.InvalidArguments;
}

fn pair(s: []const u8, sep: u8) !ops.Size {
    const i = std.mem.findScalar(u8, s, sep) orelse return error.InvalidArguments;
    return .{ .w = try number(s[0..i]), .h = try number(s[i + 1 ..]) };
}

fn cropRect(src: codec.RgbaSurface, flags: Flags) !ops.Rect {
    if (flags.get(.aspect)) |aspect| {
        if (flags.count() != 1) return error.InvalidArguments;
        return ops.centered(src, try pair(aspect, ':'));
    }
    return .{
        .x = try number(flags.get(.x)),
        .y = try number(flags.get(.y)),
        .w = try number(flags.get(.w)),
        .h = try number(flags.get(.h)),
    };
}

const Cli = struct {
    io: Io,
    dir: Io.Dir,
    allocator: std.mem.Allocator,
    out: *Io.Writer,

    fn run(self: Cli, args: Args) !void {
        if (args.len == 0 or std.mem.eql(u8, args[0], "--help")) return self.out.writeAll(usage);
        if (!std.mem.eql(u8, args[0], "img")) return error.InvalidArguments;
        if (args.len == 1 or std.mem.eql(u8, args[1], "--help")) return self.out.writeAll(usage);
        const cmd = std.meta.stringToEnum(Command, args[1]) orelse return error.InvalidArguments;
        const end: usize = if (cmd == .info or cmd == .sheet) 3 else 4;
        if (args.len < end) return error.InvalidArguments;
        for (args[2..end]) |arg| {
            if (std.mem.startsWith(u8, arg, "--")) return error.InvalidArguments;
        }
        var tail = args[end..];
        const flags = try parseFlags(&tail, .initMany(switch (cmd) {
            .info => &.{.json},
            .crop => &.{ .x, .y, .w, .h, .aspect },
            .resize => &.{ .w, .h },
            .diff => &.{ .grid, .threshold, .out, .json },
            .sheet => &.{ .cols, .pad },
        }));
        if (cmd != .sheet and tail.len != 0) return error.InvalidArguments;
        switch (cmd) {
            .info => try self.info(args[2], flags.contains(.json)),
            .crop, .resize => {
                var src = try self.load(args[2]);
                defer src.deinit(self.allocator);
                var dst = if (cmd == .crop)
                    try ops.crop(self.allocator, src, try cropRect(src, flags))
                else
                    try ops.resize(self.allocator, src, .{ .w = try number(flags.get(.w)), .h = try number(flags.get(.h)) });
                defer dst.deinit(self.allocator);
                try self.save(args[3], dst);
            },
            .diff => try self.compare(args[2], args[3], flags),
            .sheet => try self.sheet(args[2], flags, tail),
        }
    }

    fn read(self: Cli, path: []const u8) ![]u8 {
        return self.dir.readFileAlloc(self.io, path, self.allocator, .limited(ops.limits.max_compressed_bytes));
    }

    fn load(self: Cli, path: []const u8) !codec.RgbaSurface {
        const bytes = try self.read(path);
        defer self.allocator.free(bytes);
        return codec.decodeImage(self.allocator, bytes, ops.limits);
    }

    fn save(self: Cli, path: []const u8, src: codec.RgbaSurface) !void {
        const bytes = try codec.encodePng(self.allocator, src.width, src.height, src.pixels);
        defer self.allocator.free(bytes);
        var file = try self.dir.createFileAtomic(self.io, path, .{ .replace = true });
        defer file.deinit(self.io);
        try file.file.writeStreamingAll(self.io, bytes);
        try file.replace(self.io);
    }

    fn json(self: Cli, value: anytype) !void {
        try std.json.Stringify.value(value, .{}, self.out);
        try self.out.writeByte('\n');
    }

    fn info(self: Cli, path: []const u8, as_json: bool) !void {
        const bytes = try self.read(path);
        defer self.allocator.free(bytes);
        const header = try codec.probeHeader(bytes);
        var src = try codec.decodeImage(self.allocator, bytes, ops.limits);
        defer src.deinit(self.allocator);
        var zeros: usize = 0;
        var is_opaque = true;
        for (0..src.pixelCount()) |i| {
            const alpha = src.pixels[i * 4 + 3];
            if (alpha == 0) zeros += 1;
            if (alpha != 255) is_opaque = false;
        }
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
        const digest = std.fmt.bytesToHex(hash, .lower);
        if (as_json) return self.json(.{
            .format = @tagName(header.format),
            .width = src.width,
            .height = src.height,
            .@"opaque" = is_opaque,
            .alpha_zero_pixels = zeros,
            .sha256 = &digest,
        });
        try self.out.print("format: {s}\nwidth: {d}\nheight: {d}\nopaque: {}\nalpha_zero_pixels: {d}\nsha256: {s}\n", .{
            @tagName(header.format), src.width, src.height, is_opaque, zeros, digest,
        });
    }

    fn compare(self: Cli, first: []const u8, second: []const u8, flags: Flags) !void {
        const threshold = std.fmt.parseFloat(f64, flags.get(.threshold) orelse "3.0") catch return error.InvalidArguments;
        var a = try self.load(first);
        defer a.deinit(self.allocator);
        var b = try self.load(second);
        defer b.deinit(self.allocator);
        const grid: ops.Size = if (flags.get(.grid)) |s| try pair(s, 'x') else .{
            .w = @min(4, a.width),
            .h = @min(4, a.height),
        };
        var heatmap = if (flags.contains(.out)) try ops.allocate(self.allocator, a.width, a.height) else null;
        defer if (heatmap) |*map| map.deinit(self.allocator);
        const result = try ops.diff(self.allocator, a, b, grid, threshold, heatmap);
        defer self.allocator.free(result.cells);
        if (heatmap) |map| try self.save(flags.get(.out).?, map);
        if (flags.contains(.json)) return self.json(result);
        try self.out.print("mean_delta_pct: {d:.6}%\nmax_channel_diff: {d}\nopaque_overlap_pct: {d:.6}%\n", .{
            result.mean_delta_pct, result.max_channel_diff, result.opaque_overlap_pct,
        });
        try self.out.print("grid: {d}x{d}, {d} cells above {d}%\n", .{ grid.w, grid.h, result.cells.len, threshold });
        for (result.cells) |cell| try self.out.print("  ({d},{d}) {d:.6}%\n", .{ cell.x, cell.y, cell.mean_delta_pct });
    }

    fn sheet(self: Cli, path: []const u8, flags: Flags, inputs: Args) !void {
        const cols = try number(flags.get(.cols));
        const pad = try number(flags.get(.pad) orelse "0");
        if (inputs.len == 0 or cols == 0) return error.InvalidArguments;
        // Probe first so only one decoded tile needs to coexist with the canvas.
        var cell: ops.Size = .{ .w = 0, .h = 0 };
        for (inputs) |input| {
            if (std.mem.startsWith(u8, input, "--")) return error.InvalidArguments;
            const bytes = try self.read(input);
            defer self.allocator.free(bytes);
            const header = try codec.probeHeader(bytes);
            _ = try ops.limits.validateDimensions(header.width, header.height);
            cell.w = @max(cell.w, header.width);
            cell.h = @max(cell.h, header.height);
        }
        const layout: ops.Sheet = .{ .cols = cols, .pad = pad, .cell = cell };
        var dst = try layout.canvas(self.allocator, inputs.len);
        defer dst.deinit(self.allocator);
        for (inputs, 0..) |input, i| {
            var tile = try self.load(input);
            defer tile.deinit(self.allocator);
            try layout.place(dst, @intCast(i), tile);
        }
        try self.save(path, dst);
    }
};
