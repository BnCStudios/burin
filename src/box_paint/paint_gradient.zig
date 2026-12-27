//! Fills boxes with a gradient.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const gradient = @import("gradient.zig");
const gradient_stops = @import("gradient_stops.zig");
const paint_fill = @import("paint_fill.zig");
const pixel_ops = @import("pixel_ops.zig");
const Canvas = @import("canvas.zig").Canvas;
const Shader = @import("gradient_shader.zig").Shader;

const Rect = geometry.Rect;

/// What to fill the box with.
pub const Paint = union(enum) {
    shader: Shader,
    /// A radial gradient without a radius shows its last colour (CSS Images 3, section 3.3.3).
    color: geometry.Color,

    /// A gradient that is as large as `rect`. Null when nothing is visible.
    pub fn init(grad: *const gradient.Gradient, rect: Rect, opacity: f32) ?Paint {
        if (!rect.isFinite() or rect.isEmpty()) return null;
        var resolved: [gradient_stops.max_stops]gradient_stops.ResolvedStop = undefined;
        switch (grad.*) {
            .linear => |*g| {
                const axis = g.direction.resolveAxis(rect.w, rect.h);
                if (!(axis.length > 1e-6)) return null;
                const n = g.resolveStops(axis.length, &resolved);
                if (n < 2) return null;
                const cx = rect.x + rect.w * 0.5;
                const cy = rect.y + rect.h * 0.5;
                const ax = axis.dx / axis.length;
                const ay = axis.dy / axis.length;
                return .{ .shader = .init(.{
                    .ax = ax,
                    .ay = ay,
                    .base = .{ 0.5 - (cx * ax + cy * ay), 0 },
                    .radial = false,
                }, g.repeating, resolved[0..n], opacity) };
            },
            .radial => |*g| {
                const geom = g.resolveGeometry(rect.w, rect.h);
                const n = g.resolveStops(geom.rx, &resolved);
                if (n < 2) return null;
                // As in Chrome, also where CSS has a gradient without a height or width.
                if (geom.rx <= 1e-6 or geom.ry <= 1e-6) return .{ .color = resolved[n - 1].color };
                const ax = 1.0 / geom.rx;
                const ay = 1.0 / geom.ry;
                return .{ .shader = .init(.{
                    .ax = ax,
                    .ay = ay,
                    .base = .{ -(rect.x + geom.cx) * ax, -(rect.y + geom.cy) * ay },
                    .radial = true,
                }, g.repeating, resolved[0..n], opacity) };
            },
        }
    }
};

/// Fills a box with round corners. The gradient is as large as the box.
pub fn fillGradient(canvas: *const Canvas, rect: Rect, radii: corner_radii.ResolvedCornerRadii, grad: *const gradient.Gradient, options: paint_fill.Options) void {
    const box = paint_fill.Placed.init(rect, radii, options) orelse return;
    fillAcross(canvas, box, grad, box.rect, options.opacity);
}

/// The same with a gradient that is as large as `across`.
pub fn fillAcross(canvas: *const Canvas, box: paint_fill.Placed, grad: *const gradient.Gradient, across: Rect, opacity: f32) void {
    if (geometry.IntClip.fromRect(box.rect).intersect(canvas.bounds()).isEmpty()) return;
    const paint = Paint.init(grad, across, opacity) orelse return;
    paint_fill.fillShape(canvas, box.rect, box.radii, switch (paint) {
        .shader => |*s| .{ .gradient = s },
        .color => |c| .{ .solid = pixel_ops.premultiplyScaled(c, opacity) },
    });
}
