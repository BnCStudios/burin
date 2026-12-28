//! Paints the shadows of boxes.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const box_shadow = @import("box_shadow.zig");
const paint_border = @import("paint_border.zig");
const paint_fill = @import("paint_fill.zig");
const pixel_ops = @import("pixel_ops.zig");
const shadow_mask = @import("shadow_mask.zig");
const Canvas = @import("canvas.zig").Canvas;
const rowSpan = @import("canvas.zig").rowSpan;
const Mask = @import("folded_mask.zig").Mask;
const Outline = @import("shape_mask.zig").Outline;

const Rect = geometry.Rect;
const IntClip = geometry.IntClip;
const Radii = corner_radii.ResolvedCornerRadii;
const BoxShadow = box_shadow.BoxShadow;

/// Larger spreads are cut to this, so that the size of the shadow stays finite.
const max_spread = 1e18;

/// Farther moves of what casts an inset shadow are cut to this. All that can be seen is nearer, and
/// with larger numbers the near side would be rounded away.
const max_reach = 1e6;

/// Paints a shadow outside of a box, whatever `shadow.inset` says. `opaque_box`
/// tells that the box will hide what is painted below it. The shadow then
/// reaches a pixel under it, so that nothing shines through where both are only
/// partly covered.
pub fn paintOuterShadow(allocator: std.mem.Allocator, canvas: *const Canvas, rect: Rect, radii: Radii, shadow: BoxShadow, opaque_box: bool, options: paint_fill.Options) geometry.Error!void {
    if (shadow.color.a == 0 or !shadow.isValid()) return;
    const box = paint_fill.Placed.init(rect, radii, options) orelse return;
    const spread = @min(shadow.spread_radius, max_spread);
    const shadow_rect = moved(box.rect.grown(spread), shadow);
    if (!shadow_rect.isFinite() or shadow_rect.isEmpty()) return;
    const shadow_radii = box.radii.outsetFor(box.rect.w, box.rect.h, spread);

    var mask = try shadow_mask.ofBox(allocator, shadow_rect, shadow_radii, shadow.blur_radius / 2.0, canvas.bounds()) orelse return;
    defer mask.deinit(allocator);
    const hidden = if (opaque_box) box.rect.grown(-1) else box.rect;
    if (hidden.isEmpty()) return paintMask(canvas, &mask, shadow.color, options.opacity, null, .outside);
    const hidden_radii = if (opaque_box) box.radii.insetEdges(1, 1, 1, 1, hidden.w, hidden.h) else box.radii;
    var hole: Outline = try .init(allocator, hidden, hidden_radii, mask.visible.y0, mask.visible.y1);
    defer hole.deinit(allocator);
    paintMask(canvas, &mask, shadow.color, options.opacity, &hole, .outside);
}

/// Paints a shadow inside of a box and its border, whatever `shadow.inset` says.
pub fn paintInsetShadow(allocator: std.mem.Allocator, canvas: *const Canvas, rect: Rect, radii: Radii, widths: geometry.BorderWidths, shadow: BoxShadow, options: paint_fill.Options) geometry.Error!void {
    if (shadow.color.a == 0 or !shadow.isValid()) return;
    const box = paint_fill.Placed.init(rect, radii, options) orelse return;
    const w = paint_border.usedWidths(widths, box.rect, options);
    const pad_rect = box.rect.inset(w);
    if (pad_rect.isEmpty()) return;
    const pad_radii = box.radii.insetEdges(w.top, w.right, w.bottom, w.left, pad_rect.w, pad_rect.h);

    const hole = moved(pad_rect.grown(-shadow.spread_radius), shadow);
    if (hole.isEmpty()) {
        return paint_fill.fillShape(canvas, pad_rect, pad_radii, .{ .solid = pixel_ops.premultiplyScaled(shadow.color, options.opacity) });
    }
    // The shape that casts the shadow ends outside of the box, near enough to
    // be seen in a wide blur.
    const reach = pad_rect.grown(shadow.blur_radius + @max(0.0, -shadow.spread_radius));
    const there: Rect = .{
        .x = reach.x + std.math.clamp(shadow.offset_x, -max_reach, max_reach),
        .y = reach.y + std.math.clamp(shadow.offset_y, -max_reach, max_reach),
        .w = reach.w,
        .h = reach.h,
    };
    const x = @min(reach.x, there.x);
    const y = @min(reach.y, there.y);
    const outer: Rect = .{
        .x = x,
        .y = y,
        .w = @max(reach.x, there.x) + reach.w - x,
        .h = @max(reach.y, there.y) + reach.h - y,
    };
    if (!hole.isFinite() or !outer.isFinite()) return;
    const picture = IntClip.fromRect(pad_rect).intersect(canvas.picture());
    const hole_radii = pad_radii.outsetFor(pad_rect.w, pad_rect.h, -shadow.spread_radius);
    var mask = try shadow_mask.around(allocator, outer, hole, hole_radii, shadow.blur_radius / 2.0, picture, canvas.bounds()) orelse return;
    defer mask.deinit(allocator);
    var shape: Outline = try .init(allocator, pad_rect, pad_radii, mask.visible.y0, mask.visible.y1);
    defer shape.deinit(allocator);
    paintMask(canvas, &mask, shadow.color, options.opacity, &shape, .inside);
}

fn moved(r: Rect, shadow: BoxShadow) Rect {
    return .{ .x = r.x + shadow.offset_x, .y = r.y + shadow.offset_y, .w = r.w, .h = r.h };
}

fn paintMask(canvas: *const Canvas, mask: *const Mask, color: geometry.Color, opacity: f32, shape: ?*const Outline, side: enum { inside, outside }) void {
    const src = pixel_ops.premultiplyScaled(color, opacity);
    if (src[3] == 0) return;
    const area = mask.visible;
    var y = area.y0;
    while (y < area.y1) : (y += 1) {
        const span = rowSpan(canvas, y, area.x0, area.x1) orelse continue;
        const row = if (shape) |s| s.row(y) else null;
        var i: usize = 0;
        while (i < span.len()) : (i += 1) {
            const x = span.x0 + @as(i32, @intCast(i));
            if (side == .outside) if (row) |r| if (x >= r.fullStart() and x < r.full_end) {
                i += @intCast(r.full_end - x - 1);
                continue;
            };
            const covered: u8 = if (shape) |s| s.at(row, x, y) else 0;
            const pixel = mask.at(x, y);
            const alpha = pixel_ops.mulDiv255(pixel.alpha, if (side == .inside) covered else 255 - covered);
            if (alpha == 0) continue;
            span.store(i, if (pixel.repeated)
                pixel_ops.overCovered(src, span.load(i), alpha)
            else
                pixel_ops.overText(src, span.load(i), alpha));
        }
    }
}
