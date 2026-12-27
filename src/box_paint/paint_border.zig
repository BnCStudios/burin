//! Strokes borders along the inside of boxes.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const paint_fill = @import("paint_fill.zig");
const box_ring = @import("box_ring.zig");
const hairline = @import("hairline.zig");
const pixel_ops = @import("pixel_ops.zig");
const Canvas = @import("canvas.zig").Canvas;
const rowSpan = @import("canvas.zig").rowSpan;
const Mask = @import("folded_mask.zig").Mask;
const Outline = @import("shape_mask.zig").Outline;

const Rect = geometry.Rect;
const BorderWidths = geometry.BorderWidths;
const IntClip = geometry.IntClip;
const Radii = corner_radii.ResolvedCornerRadii;

/// The widths that `strokeBorder` paints for a box that `Placed` has checked.
pub fn usedWidths(widths: BorderWidths, rect: Rect, options: paint_fill.Options) BorderWidths {
    const known = widths.within(rect);
    return if (options.snap) known.snapped() else known;
}

/// A border of one colour. One that leaves no room inside fills the box.
pub fn strokeBorder(allocator: std.mem.Allocator, canvas: *const Canvas, rect: Rect, radii: Radii, widths: BorderWidths, color: geometry.Color, options: paint_fill.Options) error{OutOfMemory}!void {
    const box = paint_fill.Placed.init(rect, radii, options) orelse return;
    const src = pixel_ops.premultiplyScaled(color, options.opacity);
    return strokeShape(allocator, canvas, box.rect, box.radii, usedWidths(widths, box.rect, options), src);
}

fn strokeShape(allocator: std.mem.Allocator, canvas: *const Canvas, rect: Rect, radii: Radii, widths: BorderWidths, src: pixel_ops.Rgba) error{OutOfMemory}!void {
    const bounds = IntClip.fromRect(rect).intersect(canvas.bounds());
    if (src[3] == 0 or widths.isZero() or bounds.isEmpty()) return;
    const inner = rect.inset(widths);
    if (inner.isEmpty()) return paint_fill.fillShape(canvas, rect, radii, .{ .solid = src });

    if (radii.isZero() and rect.isWhole() and widths.isWhole()) {
        const sides = [_]Rect{
            .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = widths.top },
            .{ .x = rect.x, .y = rect.y + rect.h - widths.bottom, .w = rect.w, .h = widths.bottom },
            .{ .x = rect.x, .y = inner.y, .w = widths.left, .h = inner.h },
            .{ .x = rect.x + rect.w - widths.right, .y = inner.y, .w = widths.right, .h = inner.h },
        };
        for (sides) |side| if (!side.isEmpty()) paint_fill.fillShape(canvas, side, .{}, .{ .solid = src });
        return;
    }

    const inner_radii = radii.insetEdges(widths.top, widths.right, widths.bottom, widths.left, inner.w, inner.h);
    if (!radii.isZero() and box_ring.evenWidth(widths, radii, inner_radii) == 1 and hairline.supports(rect)) {
        return hairline.strokeInside(canvas, rect, radii, src);
    }
    if (try box_ring.coverage(allocator, rect, radii, widths, inner, inner_radii, bounds)) |ring| {
        var mask = ring;
        defer mask.deinit(allocator);
        return drawRing(canvas, &mask, src);
    }

    var outer_shape: Outline = try .init(allocator, rect, radii, bounds.y0, bounds.y1);
    defer outer_shape.deinit(allocator);
    var inner_shape: Outline = try .init(allocator, inner, inner_radii, bounds.y0, bounds.y1);
    defer inner_shape.deinit(allocator);
    var y = bounds.y0;
    while (y < bounds.y1) : (y += 1) {
        const span = rowSpan(canvas, y, bounds.x0, bounds.x1) orelse continue;
        const out_row = outer_shape.row(y);
        const in_row = inner_shape.row(y);
        var i: usize = 0;
        while (i < span.len()) : (i += 1) {
            const x = span.x0 + @as(i32, @intCast(i));
            if (in_row) |r| if (x >= r.fullStart() and x < r.full_end) {
                i += @intCast(r.full_end - x - 1);
                continue;
            };
            const cov = outer_shape.at(out_row, x, y) -| inner_shape.at(in_row, x, y);
            if (cov != 0) span.store(i, pixel_ops.overCovered(src, span.load(i), cov));
        }
    }
}

fn drawRing(canvas: *const Canvas, mask: *const Mask, src: pixel_ops.Rgba) void {
    const area = mask.visible;
    var y = area.y0;
    while (y < area.y1) : (y += 1) {
        const span = rowSpan(canvas, y, area.x0, area.x1) orelse continue;
        var i: usize = 0;
        while (i < span.len()) : (i += 1) {
            const x = span.x0 + @as(i32, @intCast(i));
            const pixel = mask.at(x, y);
            if (pixel.alpha == 0) {
                if (pixel.repeated) i += @intCast(mask.repeatEnd() - x - 1);
                continue;
            }
            span.store(i, if (pixel.paired)
                pixel_ops.overPair(src, span.load(i), pixel.alpha)
            else
                pixel_ops.overCovered(src, span.load(i), pixel.alpha));
        }
    }
}
