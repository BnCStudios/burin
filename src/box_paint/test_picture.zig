//! A picture for the tests to paint on.

const std = @import("std");
const geometry = @import("geometry.zig");
const Canvas = @import("canvas.zig").Canvas;
const rowSpan = @import("canvas.zig").rowSpan;

const testing = std.testing;

pub const Rgb = [3]u8;

pub const Picture = struct {
    pixels: []u8,
    canvas: Canvas,

    pub fn init(width: u32, height: u32, background: geometry.Color) !Picture {
        const pixels = try testing.allocator.alloc(u8, @as(usize, width) * height * 4);
        errdefer testing.allocator.free(pixels);
        var self: Picture = .{ .pixels = pixels, .canvas = try .init(pixels, width, height) };
        self.clear(background);
        return self;
    }

    pub fn deinit(self: *Picture) void {
        testing.allocator.free(self.pixels);
    }

    pub fn clear(self: *Picture, color: geometry.Color) void {
        const all: [][4]u8 = @ptrCast(self.pixels);
        @memset(all, .{ color.r, color.g, color.b, color.a });
    }

    pub fn rgba(self: *const Picture, x: usize, y: usize) [4]u8 {
        return self.pixels[(y * self.canvas.stride + x) * 4 ..][0..4].*;
    }

    pub fn at(self: *const Picture, x: usize, y: usize) Rgb {
        return self.rgba(x, y)[0..3].*;
    }

    pub fn expectRed(self: *const Picture, x: usize, y: usize, expected: []const u8) !void {
        var actual: [64]u8 = undefined;
        for (actual[0..expected.len], x..) |*v, at_x| v.* = self.rgba(at_x, y)[0];
        try testing.expectEqualSlices(u8, expected, actual[0..expected.len]);
    }
};

test "a picture knows its pixels" {
    var p: Picture = try .init(3, 2, .rgb(0x102030));
    defer p.deinit();
    rowSpan(&p.canvas, 1, 2, 3).?.store(0, .{ 9, 8, 7, 255 });
    try testing.expectEqual(Rgb{ 9, 8, 7 }, p.at(2, 1));
    try p.expectRed(0, 1, &.{ 16, 16, 9 });
}
