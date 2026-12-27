//! The caller's pixels: RGBA, 8 bits each, row by row from the top.

const std = @import("std");
const geometry = @import("geometry.zig");
const pixel_ops = @import("pixel_ops.zig");

const IntClip = geometry.IntClip;
const Rgba = pixel_ops.Rgba;

pub const Canvas = struct {
    pixels: []u8,
    width: u32,
    height: u32,
    /// Pixels from one row to the next.
    stride: u32,
    alpha: Alpha = .straight,
    /// Nothing outside of this is painted. Painting in parts gives the same
    /// pixels as painting at once.
    clip: IntClip = everything,

    pub const Alpha = enum { straight, premultiplied };

    pub const max_dimension = 1_000_000;

    const everything: IntClip = .{ .x0 = 0, .y0 = 0, .x1 = max_dimension, .y1 = max_dimension };

    /// `pixels` must have at least four bytes for each pixel.
    pub fn init(pixels: []u8, width: u32, height: u32) error{InvalidCanvas}!Canvas {
        return initStride(pixels, width, height, width);
    }

    pub fn initStride(pixels: []u8, width: u32, height: u32, stride: u32) error{InvalidCanvas}!Canvas {
        if (width == 0 or height == 0 or width > max_dimension or height > max_dimension or stride < width) return error.InvalidCanvas;
        // Below 2^52 + 2^20, so the sum fits.
        const count = @as(u64, stride) * (height - 1) + width;
        if (pixels.len / 4 < count) return error.InvalidCanvas;
        return .{ .pixels = pixels, .width = width, .height = height, .stride = stride };
    }

    /// The same pixels with a clip that is smaller by what is outside of `area`.
    pub fn clipped(self: Canvas, area: IntClip) Canvas {
        var out = self;
        out.clip = self.clip.intersect(area);
        return out;
    }

    /// All pixels, whatever the clip is.
    pub fn picture(self: *const Canvas) IntClip {
        return .{ .x0 = 0, .y0 = 0, .x1 = @intCast(self.width), .y1 = @intCast(self.height) };
    }

    /// The pixels that may change.
    pub fn bounds(self: *const Canvas) IntClip {
        return self.picture().intersect(self.clip);
    }

    /// The part of row `y` from `x0` up to `x1` that may change.
    pub fn span(self: *const Canvas, y: i32, x0: i32, x1: i32) ?Span {
        const area = self.bounds();
        const a = @max(x0, area.x0);
        const b = @min(x1, area.x1);
        if (y < area.y0 or y >= area.y1 or b <= a) return null;
        const start = (@as(usize, @intCast(y)) * self.stride + @as(usize, @intCast(a))) * 4;
        return .{
            .x0 = a,
            .bytes = self.pixels[start..][0 .. @as(usize, @intCast(b - a)) * 4],
            .straight = self.alpha == .straight,
        };
    }
};

/// Neighbouring pixels of one row.
pub const Span = struct {
    x0: i32,
    bytes: []u8,
    straight: bool,

    pub fn len(self: Span) usize {
        return self.bytes.len / 4;
    }

    /// A premultiplied pixel, whatever the canvas has.
    pub inline fn load(self: Span, i: usize) Rgba {
        const px: Rgba = self.bytes[i * 4 ..][0..4].*;
        if (!self.straight or px[3] == 255) return px;
        return pixel_ops.premultiply(.{ .r = px[0], .g = px[1], .b = px[2] }, px[3]);
    }

    pub inline fn store(self: Span, i: usize, value: Rgba) void {
        self.bytes[i * 4 ..][0..4].* = if (!self.straight or value[3] == 255) value else pixel_ops.unpremultiply(value);
    }
};

test "a canvas checks its size" {
    var pixels: [4 * 12]u8 = undefined;
    _ = try Canvas.init(&pixels, 4, 3);
    // The last row needs no room after its pixels.
    _ = try Canvas.initStride(&pixels, 2, 3, 5);
    try std.testing.expectError(error.InvalidCanvas, Canvas.initStride(&pixels, 3, 3, 5));
    try std.testing.expectError(error.InvalidCanvas, Canvas.init(&pixels, 4, 4));
    try std.testing.expectError(error.InvalidCanvas, Canvas.init(&pixels, 0, 4));
    try std.testing.expectError(error.InvalidCanvas, Canvas.initStride(&pixels, 4, 1, 3));
    const most = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidCanvas, Canvas.initStride(&pixels, most, most, most));
    try std.testing.expectError(error.InvalidCanvas, Canvas.initStride(&pixels, 1, 1_000_000, most));
}

test "spans stay inside of the canvas and the clip" {
    var pixels: [4 * 12]u8 = @splat(0);
    const canvas = try Canvas.init(&pixels, 4, 3);
    try std.testing.expectEqual(4, canvas.span(2, -1000, 1000).?.len());
    try std.testing.expectEqual(null, canvas.span(3, 0, 4));
    const part = canvas.clipped(.{ .x0 = 1, .y0 = 1, .x1 = std.math.maxInt(i32), .y1 = 2 });
    try std.testing.expectEqual(3, part.span(1, std.math.minInt(i32), std.math.maxInt(i32)).?.len());
    try std.testing.expectEqual(null, part.span(0, 0, 4));
    try std.testing.expectEqual(null, part.clipped(.{ .x0 = 3, .y0 = 0, .x1 = 1, .y1 = 2 }).span(1, 0, 4));
}
