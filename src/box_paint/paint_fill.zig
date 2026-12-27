//! Fills boxes with a colour or a gradient.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const box_sdf = @import("box_sdf.zig");
const aa_fill = @import("aa_fill.zig");
const pixel_ops = @import("pixel_ops.zig");
const canvas_mod = @import("canvas.zig");
const Shader = @import("gradient_shader.zig").Shader;

const Rect = geometry.Rect;
const Radii = corner_radii.ResolvedCornerRadii;
const IntClip = geometry.IntClip;
const Canvas = canvas_mod.Canvas;
const rowSpan = canvas_mod.rowSpan;
const Span = canvas_mod.Span;
const Rgba = pixel_ops.Rgba;

pub const Options = struct {
    opacity: f32 = 1,
    /// Moves the sides of the box, and the widths of its border, to whole
    /// pixels, as Chrome does. Otherwise the pixels at the sides are covered in part.
    snap: bool = true,
};

/// A box that can be painted.
pub const Placed = struct {
    rect: Rect,
    radii: Radii,

    /// Null if there is nothing to paint.
    pub fn init(rect: Rect, radii: Radii, options: Options) ?Placed {
        if (!rect.isFinite() or rect.isEmpty()) return null;
        var self: Placed = .{ .rect = if (options.snap) rect.snapped() else rect, .radii = radii };
        if (!self.rect.isFinite() or self.rect.isEmpty()) return null;
        self.radii.clampToBox(self.rect.w, self.rect.h);
        return self;
    }
};

pub const Source = union(enum) {
    /// Premultiplied.
    solid: Rgba,
    gradient: *const Shader,

    fn full(self: Source, span: Span, y: i32) void {
        switch (self) {
            .solid => |color| {
                if (color[3] == 255) {
                    const pixels: [][4]u8 = @ptrCast(span.bytes);
                    @memset(pixels, color);
                } else for (0..span.len()) |i| span.store(i, pixel_ops.over(color, span.load(i)));
            },
            .gradient => |g| for (0..span.len()) |i| {
                const x = span.x0 + @as(i32, @intCast(i));
                if (!g.clear(x, y)) span.store(i, g.over(span.load(i), x, y, 255));
            },
        }
    }

    fn covered(self: Source, span: Span, y: i32, coverage: []const u8, row: *const aa_fill.Row, masked: bool) void {
        for (coverage, 0..) |c, i| {
            if (c == 0) continue;
            const x = span.x0 + @as(i32, @intCast(i));
            const d = span.load(i);
            span.store(i, switch (self) {
                .gradient => |g| if (g.clear(x, y)) continue else g.over(d, x, y, c),
                .solid => |color| if (!masked and inPair(row, x))
                    pixel_ops.overPair(color, d, c)
                else
                    pixel_ops.overCovered(color, d, c),
            });
        }
    }

    fn inPair(row: *const aa_fill.Row, x: i32) bool {
        for (row.pairs) |pair| if (pair) |p| if (x == p or x == p + 1) return true;
        return false;
    }
};

const Painter = struct {
    canvas: *const Canvas,
    source: Source,
    masked: bool,

    pub fn row(self: *const Painter, r: aa_fill.Row) void {
        self.edge(&r, r.x0, r.left);
        if (rowSpan(self.canvas, r.y, r.fullStart(), r.full_end)) |span| self.source.full(span, r.y);
        self.edge(&r, r.full_end, r.right);
    }

    fn edge(self: *const Painter, r: *const aa_fill.Row, x0: i32, coverage: []const u8) void {
        const span = rowSpan(self.canvas, r.y, x0, x0 + @as(i32, @intCast(coverage.len))) orelse return;
        self.source.covered(span, r.y, coverage[@intCast(span.x0 - x0)..][0..span.len()], r, self.masked);
    }
};

/// Requires a box that `Placed` has checked.
pub fn fillShape(canvas: *const Canvas, rect: Rect, radii: Radii, source: Source) void {
    const clip = IntClip.fromRect(rect).intersect(canvas.bounds());
    if (clip.isEmpty()) return;
    if (source == .solid and source.solid[3] == 0) return;
    const plain = radii.isZero() and rect.isWhole();
    const painter: Painter = .{ .canvas = canvas, .source = source, .masked = !plain and aa_fill.usesMask(rect) };
    if (!plain and aa_fill.supports(rect)) return aa_fill.fill(rect, radii, .auto, &painter);

    var y = clip.y0;
    while (y < clip.y1) : (y += 1) {
        if (plain) {
            painter.row(.{ .y = y, .x0 = clip.x0, .left = &.{}, .full_end = clip.x1, .right = &.{} });
            continue;
        }
        var x = clip.x0;
        while (x < clip.x1) {
            var buffer: [256]u8 = undefined;
            const coverage = buffer[0..@min(buffer.len, @as(usize, @intCast(clip.x1 - x)))];
            for (coverage, 0..) |*c, i| {
                const px = @as(f32, @floatFromInt(x + @as(i32, @intCast(i)))) + 0.5;
                c.* = pixel_ops.unitToByte(0.5 - box_sdf.roundedRectSdf(px, @as(f32, @floatFromInt(y)) + 0.5, rect, radii));
            }
            const end = x + @as(i32, @intCast(coverage.len));
            painter.row(.{ .y = y, .x0 = x, .left = coverage, .full_end = end, .right = &.{} });
            x = end;
        }
    }
}

/// Fills a box with round corners.
pub fn fillBox(canvas: *const Canvas, rect: Rect, radii: Radii, color: geometry.Color, options: Options) void {
    const box = Placed.init(rect, radii, options) orelse return;
    fillShape(canvas, box.rect, box.radii, .{ .solid = pixel_ops.premultiplyScaled(color, options.opacity) });
}
