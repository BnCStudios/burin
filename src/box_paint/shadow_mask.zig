//! The coverage of a blurred shadow. As in Skia, only the corners and one line
//! of each side are blurred if the shape is large enough, and that line is
//! repeated; the two parts are blended with different rounding.
//!
//! Derived from Skia (SkBlurMaskFilterImpl.cpp, SkBlurMask.cpp), Copyright 2006
//! The Android Open Source Project; see skia.LICENSE beside this file.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const aa_fill = @import("aa_fill.zig");
const box_ring = @import("box_ring.zig");
const blur_mask = @import("blur_mask.zig");
const pixel_ops = @import("pixel_ops.zig");
const Mask = @import("folded_mask.zig").Mask;
const Outline = @import("shape_mask.zig").Outline;

const Rect = geometry.Rect;
const Radii = corner_radii.ResolvedCornerRadii;
const IntClip = geometry.IntClip;

/// The shadow of a box. Null if none of it is in `clip`.
pub fn ofBox(allocator: std.mem.Allocator, rect: Rect, radii: Radii, sigma: f32, clip: IntClip) geometry.Error!?Mask {
    if (radii.isZero() and sigma > 0) {
        if (SharpFold.init(rect, .init(sigma))) |fold| {
            const visible = fold.whole.intersect(clip);
            return if (visible.isEmpty()) null else try fold.mask(allocator, visible);
        }
    }
    const blur: blur_mask.Blur = .init(sigma);
    const margin = blur.border();
    const whole = IntClip.fromRect(rect).expand(margin);
    const visible = whole.intersect(clip);
    if (visible.isEmpty()) return null;

    if (blur != .none and !radii.isZero()) if (small(rect, radii, margin)) |s| {
        const bounds: IntClip = .{ .x0 = 0, .y0 = 0, .x1 = @as(i32, @intFromFloat(s.rect.w)) + 2 * margin, .y1 = @as(i32, @intFromFloat(s.rect.h)) + 2 * margin };
        const stretch: Mask.Stretch = .{
            .column = s.column,
            .row = s.row,
            .wider = whole.x1 - whole.x0 - bounds.x1,
            .higher = whole.y1 - whole.y0 - bounds.y1,
        };
        if (stretch.wider >= 0 and stretch.higher >= 0) {
            if (try blurred(allocator, .{ .x = @floatFromInt(margin), .y = @floatFromInt(margin), .w = s.rect.w, .h = s.rect.h }, radii, blur, bounds)) |alphas| return .{
                .alphas = alphas,
                .bounds = .{ .x0 = whole.x0, .y0 = whole.y0, .x1 = whole.x0 + bounds.x1, .y1 = whole.y0 + bounds.y1 },
                .visible = visible,
                .stretch = stretch,
            };
        }
    };
    const bounds = visible.expand(margin).intersect(whole);
    const alphas = try blurred(allocator, rect, radii, blur, bounds) orelse return error.MaskTooLarge;
    return .{ .alphas = alphas, .bounds = bounds, .visible = visible };
}

/// The shadow of everything in `outer` that is not in `hole`. Null if none of
/// it is in `clip`. The coverage of a path depends on where the mask ends, so
/// the mask has everything in `picture`, and any `clip` in it gives the same pixels.
pub fn around(allocator: std.mem.Allocator, outer: Rect, hole: Rect, hole_radii: Radii, sigma: f32, picture: IntClip, clip: IntClip) geometry.Error!?Mask {
    const blur: blur_mask.Blur = .init(sigma);
    const all = IntClip.fromRect(outer).expand(blur.border()).intersect(picture);
    const visible = all.intersect(clip);
    if (visible.isEmpty()) return null;
    const bounds = all.expand(blur.border());
    const alphas = try allocator.alloc(u8, bounds.maskSize() orelse return error.MaskTooLarge);
    errdefer allocator.free(alphas);
    const done = !hole_radii.isZero() and try box_ring.around(allocator, bounds, outer, hole, hole_radii, alphas);
    if (!done) {
        try writeOutline(allocator, alphas, bounds, outer, .{}, .cover);
        try writeOutline(allocator, alphas, bounds, hole, hole_radii, .uncover);
    }
    try blur.apply(allocator, alphas, bounds.width(), bounds.height());
    return .{ .alphas = alphas, .bounds = bounds, .visible = visible };
}

/// How Skia blurs a sharp box that is large enough: each side is first moved to the nearest pixel
/// (`SkBlurMask::BlurRect`), so the blur only knows whole pixels. Smaller ones keep their fractions,
/// because they are blurred as other shapes are. Chrome shows both.
const SharpFold = struct {
    curve: blur_mask.BoxCurve,
    /// With the blur.
    whole: IntClip,
    stretch: Mask.Stretch,

    /// Null if the box is too small.
    fn init(rect: Rect, curve: blur_mask.BoxCurve) ?SharpFold {
        const margin = curve.border();
        const x0 = @floor(rect.x + 0.5);
        const y0 = @floor(rect.y + 0.5);
        const box = IntClip.fromRect(.{ .x = x0, .y = y0, .w = @floor(rect.x + rect.w + 0.5) - x0, .h = @floor(rect.y + rect.h + 0.5) - y0 });
        // The size of `SkBlurMaskFilterImpl::filterRectsToNine` counts all pixels that the box touches.
        const touched = IntClip.fromRect(rect);
        const column = (box.x1 - box.x0) - (touched.x1 - touched.x0) + 2 * @as(i32, margin) + 2;
        const row = (box.y1 - box.y0) - (touched.y1 - touched.y0) + 2 * @as(i32, margin) + 2;
        const stretch: Mask.Stretch = .{
            .column = column,
            .row = row,
            .wider = touched.x1 - touched.x0 - (column + 1),
            .higher = touched.y1 - touched.y0 - (row + 1),
        };
        if (stretch.wider < 0 or stretch.higher < 0) return null;
        // What is left without the middle must be a box, too.
        if (kept(column, rect.x, rect.w, touched.x0, touched.x1) < 2 or kept(row, rect.y, rect.h, touched.y0, touched.y1) < 2) return null;
        return .{ .curve = curve, .whole = box.expand(margin), .stretch = stretch };
    }

    /// How long the box is without its middle: the pixels up to `middle`, but not what the box
    /// does not cover of the pixels at its ends.
    fn kept(middle: i32, start: f32, size: f32, first: i32, end: i32) f32 {
        const before = start - @as(f32, @floatFromInt(first));
        const after = @as(f32, @floatFromInt(end)) - (start + size);
        return @as(f32, @floatFromInt(middle + 1)) - before - after;
    }

    fn mask(self: SharpFold, allocator: std.mem.Allocator, visible: IntClip) error{OutOfMemory}!Mask {
        const bounds: IntClip = .{ .x0 = self.whole.x0, .y0 = self.whole.y0, .x1 = self.whole.x1 - self.stretch.wider, .y1 = self.whole.y1 - self.stretch.higher };
        const width: usize = bounds.width();
        const height: usize = bounds.height();
        const lines = try allocator.alloc(u8, width + height);
        defer allocator.free(lines);
        const across = lines[0..width];
        const down = lines[width..];
        self.curve.fill(across);
        self.curve.fill(down);
        const alphas = try allocator.alloc(u8, width * height);
        for (alphas, 0..) |*v, i| v.* = pixel_ops.mulDiv255(across[i % width], down[i / width]);
        // Skia fills the middle, whatever the pixel there has (`draw_nine`).
        alphas[@as(usize, @intCast(self.stretch.row)) * width + @as(usize, @intCast(self.stretch.column))] = 255;
        return .{ .alphas = alphas, .bounds = bounds, .visible = visible, .stretch = self.stretch };
    }
};

/// Whole numbers up to here are exact, also after adding a margin.
const largest = 1e6;

const Small = struct { rect: Rect, column: i32, row: i32 };

/// The smallest box with the same corners and a line between their blurs.
fn small(rect: Rect, r: Radii, margin: u31) ?Small {
    if (!(rect.w <= largest and rect.h <= largest)) return null;
    const m: f32 = @floatFromInt(margin);
    const left = @ceil(@max(r.tl_x, r.bl_x)) + m;
    const top = @ceil(@max(r.tl_y, r.tr_y)) + m;
    const w = left + @ceil(@max(r.tr_x, r.br_x)) + m + 1;
    const h = top + @ceil(@max(r.bl_y, r.br_y)) + m + 1;
    if (w >= rect.w or h >= rect.h) return null;
    return .{ .rect = .{ .x = 0, .y = 0, .w = w, .h = h }, .column = @intFromFloat(left + m), .row = @intFromFloat(top + m) };
}

/// Null if there are too many pixels in `bounds`.
fn blurred(allocator: std.mem.Allocator, rect: Rect, radii: Radii, blur: blur_mask.Blur, bounds: IntClip) error{OutOfMemory}!?[]u8 {
    const alphas = try allocator.alloc(u8, bounds.maskSize() orelse return null);
    errdefer allocator.free(alphas);
    @memset(alphas, 0);
    if (aa_fill.supports(rect)) {
        var writer: Writer = .{ .alphas = alphas, .bounds = bounds };
        aa_fill.fill(rect, radii, .auto, &writer);
    } else try writeOutline(allocator, alphas, bounds, rect, radii, .cover);
    try blur.apply(allocator, alphas, bounds.width(), bounds.height());
    return alphas;
}

fn writeOutline(allocator: std.mem.Allocator, alphas: []u8, bounds: IntClip, rect: Rect, radii: Radii, how: enum { cover, uncover }) error{OutOfMemory}!void {
    var outline: Outline = try .init(allocator, rect, radii, bounds.y0, bounds.y1);
    defer outline.deinit(allocator);
    const width: usize = @intCast(bounds.x1 - bounds.x0);
    var y = bounds.y0;
    while (y < bounds.y1) : (y += 1) {
        const row = outline.row(y);
        const line = alphas[@as(usize, @intCast(y - bounds.y0)) * width ..][0..width];
        for (line, 0..) |*v, i| {
            const covered = outline.at(row, bounds.x0 + @as(i32, @intCast(i)), y);
            v.* = if (how == .cover) covered else v.* -| covered;
        }
    }
}

const Writer = struct {
    alphas: []u8,
    bounds: IntClip,

    pub fn row(self: *Writer, r: aa_fill.Row) void {
        const b = self.bounds;
        if (r.y < b.y0 or r.y >= b.y1) return;
        const width: usize = @intCast(b.x1 - b.x0);
        const line = self.alphas[@as(usize, @intCast(r.y - b.y0)) * width ..][0..width];
        var x = @max(r.x0, b.x0);
        while (x < @min(r.end(), b.x1)) : (x += 1) line[@intCast(x - b.x0)] = r.at(x);
    }
};
