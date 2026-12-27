//! PNG images for `host.Surface`. Decodes the 8-bit color types without
//! interlacing and scales a whole set down until the image atlas holds it.
const std = @import("std");
const ui = @import("components.zig");
const images = @import("image_atlas.zig");

/// Straight RGBA rows from the top.
pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,
};

const max_side = 8192;
const signature = "\x89PNG\r\n\x1a\n";

/// The caller owns `pixels`. Checksums are ignored.
pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) !Image {
    if (!std.mem.startsWith(u8, bytes, signature)) return error.NotPng;
    var width: u32 = 0;
    var height: u32 = 0;
    var color: u8 = 0;
    var palette: []const u8 = &.{};
    var alpha: []const u8 = &.{};
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    var rest = bytes[signature.len..];
    while (true) {
        if (rest.len < 12) return error.InvalidPng;
        const len = std.mem.readInt(u32, rest[0..4], .big);
        if (len > rest.len - 12) return error.InvalidPng;
        const kind = rest[4..8];
        const body = rest[8..][0..len];
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len != 13 or width != 0) return error.InvalidPng;
            width = std.mem.readInt(u32, body[0..4], .big);
            height = std.mem.readInt(u32, body[4..8], .big);
            color = body[9];
            if (width == 0 or height == 0) return error.InvalidPng;
            if (width > max_side or height > max_side or body[8] != 8 or body[12] != 0) return error.UnsupportedPng;
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            palette = body;
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            alpha = body;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try data.appendSlice(gpa, body);
        } else if (std.mem.eql(u8, kind, "IEND")) break;
        rest = rest[12 + len ..];
    }
    if (width == 0) return error.InvalidPng;
    const channels: usize = switch (color) {
        0, 3 => 1,
        2 => 3,
        4 => 2,
        6 => 4,
        else => return error.InvalidPng,
    };

    const stride = width * channels;
    const rows = try gpa.alloc(u8, stride * 2);
    defer gpa.free(rows);
    @memset(rows, 0);
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var source: std.Io.Reader = .fixed(data.items);
    var stream: std.compress.flate.Decompress = .init(&source, .zlib, window);
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    errdefer gpa.free(pixels);
    var previous = rows[0..stride];
    var row = rows[stride..];
    for (0..height) |y| {
        const filter = stream.reader.takeByte() catch return error.InvalidPng;
        stream.reader.readSliceAll(row) catch return error.InvalidPng;
        for (row, 0..) |*byte, i| {
            const left = if (i >= channels) row[i - channels] else 0;
            const above = previous[i];
            byte.* +%= switch (filter) {
                0 => 0,
                1 => left,
                2 => above,
                3 => @intCast((@as(u16, left) + above) / 2),
                4 => paeth(left, above, if (i >= channels) previous[i - channels] else 0),
                else => return error.InvalidPng,
            };
        }
        for (0..width) |x| {
            const in = row[x * channels ..][0..channels];
            pixels[(y * width + x) * 4 ..][0..4].* = switch (color) {
                0 => .{ in[0], in[0], in[0], if (alpha.len >= 2 and alpha[1] == in[0]) 0 else 255 },
                2 => .{ in[0], in[1], in[2], if (alpha.len >= 6 and alpha[1] == in[0] and alpha[3] == in[1] and alpha[5] == in[2]) 0 else 255 },
                3 => blk: {
                    const at = @as(usize, in[0]) * 3;
                    if (at + 3 > palette.len) return error.InvalidPng;
                    break :blk .{ palette[at], palette[at + 1], palette[at + 2], if (in[0] < alpha.len) alpha[in[0]] else 255 };
                },
                4 => .{ in[0], in[0], in[0], in[1] },
                6 => .{ in[0], in[1], in[2], in[3] },
                else => unreachable,
            };
        }
        std.mem.swap([]u8, &previous, &row);
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn paeth(left: u8, above: u8, corner: u8) u8 {
    const estimate = @as(i16, left) + above - corner;
    const a = @abs(estimate - left);
    const b = @abs(estimate - above);
    const c = @abs(estimate - corner);
    return if (a <= b and a <= c) left else if (b <= c) above else corner;
}

/// Averages every source pixel that a destination pixel covers, weighted by
/// alpha so that transparent pixels add no color.
fn shrink(gpa: std.mem.Allocator, image: Image, width: u32, height: u32) ![]u8 {
    const out = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| {
        const top = y * image.height / height;
        const bottom = @max(top + 1, (y + 1) * image.height / height);
        for (0..width) |x| {
            const left = x * image.width / width;
            const right = @max(left + 1, (x + 1) * image.width / width);
            var sum: [4]u64 = @splat(0);
            for (top..bottom) |sy| for (left..right) |sx| {
                const in = image.pixels[(sy * image.width + sx) * 4 ..][0..4];
                for (0..3) |c| sum[c] += @as(u64, in[c]) * in[3];
                sum[3] += in[3];
            };
            const count = (bottom - top) * (right - left);
            const to = out[(y * width + x) * 4 ..][0..4];
            for (0..3) |c| to[c] = if (sum[3] == 0) 0 else @intCast((sum[c] + sum[3] / 2) / sum[3]);
            to[3] = @intCast((sum[3] + count / 2) / count);
        }
    }
    return out;
}

/// Images that share one atlas.
pub const Set = struct {
    const Member = struct { src: []const u8, image: Image, columns: u32 = 1, rows: u32 = 1 };

    gpa: std.mem.Allocator,
    members: std.ArrayList(Member) = .empty,

    pub fn deinit(self: *Set) void {
        for (self.members.items) |member| self.gpa.free(member.image.pixels);
        self.members.deinit(self.gpa);
    }

    /// True when another node already loaded this path.
    pub fn reuse(self: *Set, image: ui.Image) bool {
        for (self.members.items) |*member| if (std.mem.eql(u8, member.src, image.src)) {
            note(member, image);
            return true;
        };
        return false;
    }

    /// Borrows the path of `image`, but not `bytes`.
    pub fn add(self: *Set, image: ui.Image, bytes: []const u8) !void {
        var member: Member = .{ .src = image.src, .image = try decode(self.gpa, bytes) };
        errdefer self.gpa.free(member.image.pixels);
        note(&member, image);
        try self.members.append(self.gpa, member);
    }

    fn note(member: *Member, image: ui.Image) void {
        const grid = image.sprite orelse return;
        member.columns = grid.columns;
        member.rows = grid.rows;
    }

    /// Fills `atlas` with every member at the largest common limit that fits.
    /// The caller owns the result.
    pub fn pack(self: *Set, atlas: *images.ImageAtlas) ![]ui.draw.ImageAsset {
        const assets = try self.gpa.alloc(ui.draw.ImageAsset, self.members.items.len);
        errdefer self.gpa.free(assets);
        var limit: u32 = @min(images.IMG_ATLAS_W, images.IMG_ATLAS_H) - 2 * images.IMG_PADDING;
        while (true) : (limit -= @max(1, limit / 8)) {
            if (limit < 8) return error.TooManyImages;
            atlas.reset();
            self.upload(atlas, assets, limit) catch |err| switch (err) {
                error.ImageAtlasPixelsFull, error.ImageTooLarge => continue,
                else => return err,
            };
            return assets;
        }
    }

    fn upload(self: *Set, atlas: *images.ImageAtlas, assets: []ui.draw.ImageAsset, limit: u32) !void {
        for (self.members.items, assets) |member, *asset| {
            const image = member.image;
            const longest = @max(image.width, image.height);
            const w = side(image.width, longest, limit, member.columns);
            const h = side(image.height, longest, limit, member.rows);
            const small = if (longest <= limit) null else try shrink(self.gpa, image, w, h);
            defer if (small) |pixels| self.gpa.free(pixels);
            asset.* = .{ .src = member.src, .entry = (try atlas.uploadRgba(@intCast(w), @intCast(h), small orelse image.pixels)).* };
            // Rounding a small side must not change the shape on screen.
            asset.entry.source_aspect = @as(f32, @floatFromInt(image.width)) / @as(f32, @floatFromInt(image.height));
        }
    }

    /// Scaled side that stays divisible into sprite cells.
    fn side(length: u32, longest: u32, limit: u32, cells: u32) u32 {
        if (longest <= limit) return length;
        const scaled = @max(1, @as(u64, length) * limit / longest);
        return @intCast(@max(cells, scaled / cells * cells));
    }
};

fn chunk(out: *std.Io.Writer, kind: *const [4]u8, body: []const u8) !void {
    try out.writeInt(u32, @intCast(body.len), .big);
    try out.writeAll(kind);
    try out.writeAll(body);
    var hash: std.hash.Crc32 = .init();
    hash.update(kind);
    hash.update(body);
    try out.writeInt(u32, hash.final(), .big);
}

const Extra = struct { *const [4]u8, []const u8 };

/// A PNG whose zlib stream stores `raw` uncompressed.
fn fixture(buffer: []u8, width: u32, height: u32, color: u8, extra: []const Extra, raw: []const u8) ![]const u8 {
    var out: std.Io.Writer = .fixed(buffer);
    try out.writeAll(signature);
    var header: [13]u8 = @splat(0);
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    header[8] = 8;
    header[9] = color;
    try chunk(&out, "IHDR", &header);
    for (extra) |each| try chunk(&out, each[0], each[1]);
    var stored: [256]u8 = undefined;
    var body: std.Io.Writer = .fixed(&stored);
    try body.writeAll("\x78\x01\x01");
    try body.writeInt(u16, @intCast(raw.len), .little);
    try body.writeInt(u16, ~@as(u16, @intCast(raw.len)), .little);
    try body.writeAll(raw);
    try body.writeInt(u32, std.hash.Adler32.hash(raw), .big);
    // Split data must decode like one chunk.
    try chunk(&out, "IDAT", body.buffered()[0..4]);
    try chunk(&out, "IDAT", body.buffered()[4..]);
    try chunk(&out, "IEND", "");
    return out.buffered();
}

test "every color type and row filter decodes" {
    const gpa = std.testing.allocator;
    var buffer: [512]u8 = undefined;
    const Case = struct { width: u32, height: u32, color: u8, extra: []const Extra = &.{}, raw: []const u8, want: []const u8 };
    for ([_]Case{
        // Rows: none, sub, up, average, paeth.
        .{ .width = 2, .height = 5, .color = 0, .raw = &.{ 0, 10, 20, 1, 10, 10, 2, 5, 5, 3, 1, 1, 4, 1, 1 }, .want = &.{
            10, 10, 10, 255, 20, 20, 20, 255, 10, 10, 10, 255, 20, 20, 20, 255, 15, 15, 15, 255, 25, 25, 25, 255,
            8,  8,  8,  255, 17, 17, 17, 255, 9,  9,  9,  255, 18, 18, 18, 255,
        } },
        .{ .width = 1, .height = 1, .color = 2, .raw = &.{ 0, 1, 2, 3 }, .want = &.{ 1, 2, 3, 255 } },
        .{ .width = 1, .height = 1, .color = 2, .extra = &.{.{ "tRNS", &.{ 0, 1, 0, 2, 0, 3 } }}, .raw = &.{ 0, 1, 2, 3 }, .want = &.{ 1, 2, 3, 0 } },
        .{ .width = 2, .height = 1, .color = 3, .extra = &.{ .{ "PLTE", &.{ 1, 2, 3, 4, 5, 6 } }, .{ "tRNS", &.{9} } }, .raw = &.{ 0, 0, 1 }, .want = &.{ 1, 2, 3, 9, 4, 5, 6, 255 } },
        .{ .width = 1, .height = 1, .color = 4, .raw = &.{ 0, 7, 8 }, .want = &.{ 7, 7, 7, 8 } },
        .{ .width = 1, .height = 1, .color = 6, .raw = &.{ 0, 1, 2, 3, 4 }, .want = &.{ 1, 2, 3, 4 } },
    }) |case| {
        const image = try decode(gpa, try fixture(&buffer, case.width, case.height, case.color, case.extra, case.raw));
        defer gpa.free(image.pixels);
        try std.testing.expectEqualSlices(u8, case.want, image.pixels);
    }
}

test "damaged and unsupported files are errors" {
    const gpa = std.testing.allocator;
    var buffer: [512]u8 = undefined;
    const good = try fixture(&buffer, 1, 1, 6, &.{}, &.{ 0, 1, 2, 3, 4 });
    for (0..good.len) |len| {
        if (decode(gpa, good[0..len])) |image| {
            gpa.free(image.pixels);
            return error.TestExpectedError;
        } else |_| {}
    }
    try std.testing.expectError(error.NotPng, decode(gpa, "GIF89a"));
    try std.testing.expectError(error.InvalidPng, decode(gpa, try fixture(&buffer, 1, 1, 6, &.{}, &.{ 9, 1, 2, 3, 4 })));
    try std.testing.expectError(error.InvalidPng, decode(gpa, try fixture(&buffer, 1, 1, 3, &.{}, &.{ 0, 0 })));
    try std.testing.expectError(error.UnsupportedPng, decode(gpa, try fixture(&buffer, max_side + 1, 1, 6, &.{}, &.{0})));
}

test "shrinking averages color by alpha" {
    const gpa = std.testing.allocator;
    var pixels = [_]u8{ 200, 0, 0, 255, 0, 90, 0, 0, 100, 0, 0, 255, 0, 90, 0, 0 };
    const small = try shrink(gpa, .{ .width = 2, .height = 2, .pixels = &pixels }, 1, 1);
    defer gpa.free(small);
    try std.testing.expectEqualSlices(u8, &.{ 150, 0, 0, 128 }, small);
    try std.testing.expectEqual(96, Set.side(1000, 1000, 100, 8));
    try std.testing.expectEqual(8, Set.side(10, 1000, 100, 8));
    try std.testing.expectEqual(60, Set.side(60, 90, 100, 8));
}
