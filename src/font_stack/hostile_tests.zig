//! Fonts whose tables end early, lie about their sizes or repeat. Each is read, shaped and drawn in
//! every way there is: nothing may fail but memory, and every mask must have the size it claims.

const std = @import("std");
const synthetic = @import("synthetic.zig");
const ttf = @import("ttf.zig");
const glyph_mod = @import("glyph.zig");
const Library = @import("library.zig").Library;
const Program = @import("bytecode_glyph.zig").Program;
const testing = std.testing;
const gpa = std.testing.allocator;

const ways = [_]struct { []const u8, u16, bool }{
    .{ "Shapes", 400, false }, // the automatic hinter, heights only
    .{ "Nowhere", 700, false }, // whole pixels, by instructions where there are any
    .{ "Nowhere", 400, true }, // slanted
};

fn exercise(bytes: []const u8) !void {
    var l: Library = .init(gpa, .{ .families = .{ .fallback = &.{"Shapes"}, .whole_pixels = true } });
    defer l.deinit();
    try l.addBytes(bytes);
    for (ways, 0..) |way, i| {
        const choice = try l.select(way[0], way[1], way[2]);
        _ = try l.lineMetrics(choice, 13);
        var glyphs = l.shaper(choice, 13, "ABAC\u{1F600}O?");
        glyphs.rtl = i == 1;
        while (try glyphs.next()) |g| {
            const mask = try l.mask(g.use, g.glyph, 13, 1);
            try testing.expectEqual(@as(usize, mask.width) * mask.height, mask.pixels.len);
        }
    }
}

const variants = [_]synthetic.Options{
    .{ .ligature = true, .pair_table = true },
    .{ .long_loca = true, .include_format12 = false, .instructions = .{
        .font = &.{ 0xB0, 2, 0x2C, 0x2F, 0x2D },
        .control_values = &.{ 0xB1, 4, 3, 0x8E, 0xB1, 0, 64, 0x44 },
        .values = &.{ 650, 100 },
        .box = &.{ 0x00, 0xB1, 1, 2, 0x2B, 0xB1, 0, 2, 0x2B, 0x30, 0x01, 0xB1, 5, 64, 0x38 },
        .widths = .{ .size = 13, .width = 11 },
    } },
};

const header = 12;
const record = 16;

fn tableCount(bytes: []const u8) usize {
    return std.mem.readInt(u16, bytes[4..6], .big);
}

test "whole fonts are drawn, so that the damaged ones are read far enough" {
    for (variants) |o| {
        const bytes = try synthetic.build(gpa, o);
        defer gpa.free(bytes);
        try exercise(bytes);
        const program = try Program.create(gpa, try .parse(bytes), 13);
        defer if (program) |p| p.destroy(gpa);
        try testing.expectEqual(o.instructions != null, program != null);
    }
}

test "every table may end at any byte" {
    for (variants) |o| {
        const bytes = try synthetic.build(gpa, o);
        defer gpa.free(bytes);
        for (0..tableCount(bytes)) |i| {
            const at = header + i * record;
            errdefer std.debug.print("{s}\n", .{bytes[at..][0..4]});
            const length = std.mem.readInt(u32, bytes[at + 12 ..][0..4], .big);
            for (0..length) |short| {
                errdefer std.debug.print("{d} of {d} bytes\n", .{ short, length });
                std.mem.writeInt(u32, bytes[at + 12 ..][0..4], @intCast(short), .big);
                try exercise(bytes);
            }
            std.mem.writeInt(u32, bytes[at + 12 ..][0..4], length, .big);
        }
    }
}

test "every number may be the smallest or the largest" {
    for (variants) |o| {
        const bytes = try synthetic.build(gpa, o);
        defer gpa.free(bytes);
        var at: usize = 0;
        while (at + 2 <= bytes.len) : (at += 2) {
            const place = bytes[at..][0..2];
            const kept = place.*;
            const old = std.mem.readInt(u16, place, .big);
            for ([_]u16{ 0, 0x7FFF, 0x8000, 0xFFFF, old -% 1, old +% 1 }) |v| {
                errdefer std.debug.print("{d} at {d}\n", .{ v, at });
                std.mem.writeInt(u16, place, v, .big);
                try exercise(bytes);
            }
            place.* = kept;
        }
    }
}

test "every table may stand for another, or twice" {
    for (variants) |o| {
        const bytes = try synthetic.build(gpa, o);
        defer gpa.free(bytes);
        const count = tableCount(bytes);
        for (0..count) |i| for (0..count) |k| {
            const tag = bytes[header + i * record ..][0..4];
            const kept = tag.*;
            defer tag.* = kept;
            tag.* = bytes[header + k * record ..][0..4].*;
            errdefer std.debug.print("{s} for {s}\n", .{ kept, tag });
            try exercise(bytes);
        };
    }
}

test "parts of glyphs that share their parts are not drawn without end" {
    const bytes = try synthetic.build(gpa, .{});
    defer gpa.free(bytes);
    // A glyph of itself, twice: 2 to the power of 8 parts if only the depth had a limit.
    const own = [_]u16{ 0xFFFF, 0, 0, 0, 0, 0x23, 0, 0, 0, 0x3, 0, 0, 0 };
    var glyf: [own.len * 2]u8 = undefined;
    for (own, 0..) |w, i| std.mem.writeInt(u16, glyf[i * 2 ..][0..2], w, .big);
    var font: ttf.Font = try .parse(bytes);
    font.glyf = &glyf;
    font.loca = &.{ 0, 0, 0, glyf.len / 2 };
    font.num_glyphs = 1;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expectError(error.CompositeDepthExceeded, font.decodeGlyph(arena.allocator(), 0));
    const mask = try glyph_mod.rasterize(gpa, font, 0, .none, .{ .size = 12 });
    try testing.expectEqual(0, mask.pixels.len);
}

test "a font lists widths for sizes that lie outside of its table" {
    // On 32-bit targets the place of the third record does not fit into a word.
    const bytes = try synthetic.build(gpa, .{ .instructions = .{
        .font = &.{0x18},
        .control_values = &.{ 0xB1, 4, 3, 0x8E },
        .box = &.{0x18},
        .widths = .{ .size = 12, .width = 11 },
    } });
    defer gpa.free(bytes);
    const at = std.mem.indexOf(u8, bytes, &.{ 0, 0, 0, 1, 0, 0, 0, 8, 12, 11 }).?;
    for ([_]u32{ 0, 1, 0x7FFFFFFF, 0x80000000, 0xFFFFFFF8, 0xFFFFFFFF }) |size| {
        std.mem.writeInt(u16, bytes[at + 2 ..][0..2], 0xFFFF, .big);
        std.mem.writeInt(u32, bytes[at + 4 ..][0..4], size, .big);
        for ([_]f32{ 12, 13 }) |pixels| {
            const program = (try Program.create(gpa, try .parse(bytes), pixels)).?;
            defer program.destroy(gpa);
            for (0..5) |g| _ = try program.advance(gpa, @intCast(g));
        }
    }
}
