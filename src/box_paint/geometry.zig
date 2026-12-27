//! Boxes, colours and pixel areas that the other files share.

const std = @import("std");

/// The most pixels that a scratch mask may have.
pub const max_mask_pixels: u64 = 4096 * 4096;

/// What painting can fail with. Boxes, radii and stops without sense are no
/// error; they paint nothing.
pub const Error = error{ OutOfMemory, MaskTooLarge };

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn isEmpty(self: Rect) bool {
        return !(self.w > 0 and self.h > 0);
    }

    pub fn isFinite(self: Rect) bool {
        return std.math.isFinite(self.x) and std.math.isFinite(self.y) and std.math.isFinite(self.w) and std.math.isFinite(self.h);
    }

    /// Whether all sides lie between pixels.
    pub fn isWhole(self: Rect) bool {
        inline for (.{ self.x, self.y, self.x + self.w, self.y + self.h }) |v| if (v != @floor(v)) return false;
        return true;
    }

    /// Smaller by a width for each side. The size may become negative.
    pub fn inset(self: Rect, by: BorderWidths) Rect {
        return .{ .x = self.x + by.left, .y = self.y + by.top, .w = self.w - by.left - by.right, .h = self.h - by.top - by.bottom };
    }

    /// Larger by the same on all sides.
    pub fn grown(self: Rect, by: f32) Rect {
        return .{ .x = self.x - by, .y = self.y - by, .w = self.w + 2.0 * by, .h = self.h + 2.0 * by };
    }

    /// Moves the sides to whole pixels, each to the nearest one, as Chrome does
    /// with every box. A thin box keeps one pixel, so that it does not vanish.
    pub fn snapped(self: Rect) Rect {
        const x = roundHalfUp(self.x);
        const y = roundHalfUp(self.y);
        return .{ .x = x, .y = y, .w = snapSize(self.x, x, self.w), .h = snapSize(self.y, y, self.h) };
    }

    fn snapSize(start: f32, snapped_start: f32, size: f32) f32 {
        const whole = roundHalfUp(start + size) - snapped_start;
        return if (whole == 0 and size > 4.0 / 64.0) 1 else whole;
    }

    fn roundHalfUp(v: f32) f32 {
        return @floor(v + 0.5);
    }
};

/// Straight alpha.
pub const Color = struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub const transparent: Color = .{ .a = 0 };
    pub const black: Color = .{};
    pub const white: Color = .{ .r = 255, .g = 255, .b = 255 };

    /// From 0xRRGGBB.
    pub fn rgb(hex: u24) Color {
        return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex) };
    }
};

/// The widths of the sides of a border, in pixels.
pub const BorderWidths = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn uniform(width: f32) BorderWidths {
        return .{ .top = width, .right = width, .bottom = width, .left = width };
    }

    pub fn isZero(self: BorderWidths) bool {
        return !(self.top > 0 or self.right > 0 or self.bottom > 0 or self.left > 0);
    }

    pub fn isWhole(self: BorderWidths) bool {
        inline for (.{ self.top, self.right, self.bottom, self.left }) |v| if (v != @floor(v)) return false;
        return true;
    }

    /// Without negative and undefined widths, and none wider than `rect`.
    pub fn within(self: BorderWidths, rect: Rect) BorderWidths {
        return .{
            .top = limited(self.top, rect.h),
            .right = limited(self.right, rect.w),
            .bottom = limited(self.bottom, rect.h),
            .left = limited(self.left, rect.w),
        };
    }

    /// Whole pixels (CSS Values 4, snapping a length as a border width):
    /// rounded down, but at least one for a border that is there.
    pub fn snapped(self: BorderWidths) BorderWidths {
        return .{ .top = snap(self.top), .right = snap(self.right), .bottom = snap(self.bottom), .left = snap(self.left) };
    }

    fn limited(width: f32, most: f32) f32 {
        return if (width > 0) @min(width, @max(0.0, most)) else 0;
    }

    fn snap(width: f32) f32 {
        return if (width > 0 and width < 1) 1 else @floor(width);
    }
};

/// Pixels from (x0, y0) up to, but without, (x1, y1).
pub const IntClip = struct {
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,

    /// Coordinates of a `Rect` beyond this are moved here. A box of up to a million pixels keeps
    /// its size wherever it reaches into a canvas, which is no larger.
    pub const limit = 1e9;

    /// The pixels that `r` touches.
    pub fn fromRect(r: Rect) IntClip {
        return .{
            .x0 = toInt(@floor(r.x)),
            .y0 = toInt(@floor(r.y)),
            .x1 = toInt(@ceil(r.x + r.w)),
            .y1 = toInt(@ceil(r.y + r.h)),
        };
    }

    /// The pixels of which at least about a half is covered.
    pub fn rounded(r: Rect) IntClip {
        return .{
            .x0 = toInt(@round(r.x)),
            .y0 = toInt(@round(r.y)),
            .x1 = toInt(@round(r.x + r.w)),
            .y1 = toInt(@round(r.y + r.h)),
        };
    }

    fn toInt(v: f32) i32 {
        if (std.math.isNan(v)) return 0;
        return @intFromFloat(std.math.clamp(v, -limit, limit));
    }

    pub fn intersect(self: IntClip, other: IntClip) IntClip {
        return .{
            .x0 = @max(self.x0, other.x0),
            .y0 = @max(self.y0, other.y0),
            .x1 = @min(self.x1, other.x1),
            .y1 = @min(self.y1, other.y1),
        };
    }

    pub fn expand(self: IntClip, by: u31) IntClip {
        return .{ .x0 = self.x0 -| by, .y0 = self.y0 -| by, .x1 = self.x1 +| by, .y1 = self.y1 +| by };
    }

    pub fn isEmpty(self: IntClip) bool {
        return self.x1 <= self.x0 or self.y1 <= self.y0;
    }

    /// Zero if the sides are in the wrong order.
    pub fn width(self: IntClip) u32 {
        return @intCast(@max(0, @as(i64, self.x1) - self.x0));
    }

    /// Zero if the sides are in the wrong order.
    pub fn height(self: IntClip) u32 {
        return @intCast(@max(0, @as(i64, self.y1) - self.y0));
    }

    /// How many bytes a mask of this area has, or null for too many.
    pub fn maskSize(self: IntClip) ?usize {
        const size = @as(u64, self.width()) * self.height();
        return if (size <= max_mask_pixels) @intCast(size) else null;
    }
};

test "boxes snap to whole pixels and thin ones keep one" {
    const testing = std.testing;
    try testing.expectEqual(Rect{ .x = 11, .y = 10, .w = 100, .h = 50 }, (Rect{ .x = 10.5, .y = 10.25, .w = 100, .h = 50 }).snapped());
    try testing.expectEqual(Rect{ .x = 10, .y = 81, .w = 200, .h = 1 }, (Rect{ .x = 10, .y = 80.5, .w = 200, .h = 0.4 }).snapped());
    try testing.expectEqual(Rect{ .x = 230, .y = 20, .w = 2, .h = 100 }, (Rect{ .x = 230.4, .y = 20, .w = 1.2, .h = 100 }).snapped());
    try testing.expectEqual(0, (Rect{ .x = 1.1, .y = 0, .w = 0.05, .h = 9 }).snapped().w);
}

test "border widths snap down, but not to nothing" {
    const widths: BorderWidths = .{ .top = 0.2, .right = 1.9, .bottom = 0, .left = 3 };
    try std.testing.expectEqual(BorderWidths{ .top = 1, .right = 1, .bottom = 0, .left = 3 }, widths.snapped());
    const wild: BorderWidths = .{ .top = std.math.nan(f32), .right = -4, .bottom = std.math.inf(f32), .left = 1e30 };
    try std.testing.expectEqual(BorderWidths{ .bottom = 20, .left = 10 }, wild.within(.{ .w = 10, .h = 20 }));
}

test "pixel areas of any box fit into 32 bits" {
    const inf = std.math.inf(f32);
    const nan = std.math.nan(f32);
    for ([_]f32{ 0, -1e30, 3e38, inf, -inf, nan }) |v| for ([_]f32{ 5, 1e30, 3e38, inf, nan }) |size| {
        const r: Rect = .{ .x = v, .y = v, .w = size, .h = size };
        for ([_]IntClip{ .fromRect(r), .rounded(r) }) |c| {
            try std.testing.expect(@max(@abs(c.x0), @abs(c.y0), @abs(c.x1), @abs(c.y1)) <= 1_000_000_000);
            _ = c.expand(std.math.maxInt(u31)).maskSize();
        }
    };
    const lo = std.math.minInt(i32);
    const hi = std.math.maxInt(i32);
    const all: IntClip = .{ .x0 = lo, .y0 = lo, .x1 = hi, .y1 = hi };
    try std.testing.expectEqual(std.math.maxInt(u32), all.expand(hi).width());
    const none: IntClip = .{ .x0 = hi, .y0 = hi, .x1 = lo, .y1 = lo };
    try std.testing.expectEqual(0, none.width() + none.height() + none.maskSize().?);
    try std.testing.expectEqual(null, (IntClip{ .x0 = 0, .y0 = 0, .x1 = 4097, .y1 = 4096 }).maskSize());
    try std.testing.expectEqual(4096 * 4096, (IntClip{ .x0 = 0, .y0 = 0, .x1 = 4096, .y1 = 4096 }).maskSize());
}
