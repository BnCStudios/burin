//! Paints a whole box in the order of CSS: shadows, background, inset shadows,
//! border.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const box_shadow = @import("box_shadow.zig");
const gradient = @import("gradient.zig");
const paint_border = @import("paint_border.zig");
const paint_fill = @import("paint_fill.zig");
const paint_gradient = @import("paint_gradient.zig");
const paint_shadow = @import("paint_shadow.zig");
const pixel_ops = @import("pixel_ops.zig");
const Canvas = @import("canvas.zig").Canvas;

const Placed = paint_fill.Placed;

pub const Box = struct {
    /// With the border.
    rect: geometry.Rect,
    radii: corner_radii.ResolvedCornerRadii = .{},
    background: ?geometry.Color = null,
    /// Over the background colour, and as large as the inside of the border.
    gradient: ?*const gradient.Gradient = null,
    border: geometry.BorderWidths = .{},
    border_color: geometry.Color = .black,
    /// The first one is on top.
    shadows: []const box_shadow.BoxShadow = &.{},
};

/// `options.opacity` counts for each part of the box, so parts below show
/// through the ones over them.
pub fn paintBox(allocator: std.mem.Allocator, canvas: *const Canvas, box: Box, options: paint_fill.Options) geometry.Error!void {
    const placed = Placed.init(box.rect, box.radii, options) orelse return;
    const widths = paint_border.usedWidths(box.border, placed.rect, options);

    const covers = if (box.background) |c| isOpaque(c, options.opacity) else false;
    var i = box.shadows.len;
    while (i > 0) {
        i -= 1;
        if (!box.shadows[i].inset) try paint_shadow.paintOuterShadow(allocator, canvas, placed.rect, placed.radii, box.shadows[i], covers, options);
    }

    const under = underBorder(placed, widths, isOpaque(box.border_color, options.opacity));
    const area = under orelse placed;
    if (box.background) |color| {
        paint_fill.fillShape(canvas, area.rect, area.radii, .{ .solid = pixel_ops.premultiplyScaled(color, options.opacity) });
    }
    if (box.gradient) |g| {
        // It goes on under the border if it can be seen there.
        const across = placed.rect.inset(widths);
        const inside = if (under != null) canvas.clipped(.rounded(across)) else canvas.*;
        paint_gradient.fillAcross(&inside, area, g, across, options.opacity);
    }

    i = box.shadows.len;
    while (i > 0) {
        i -= 1;
        if (box.shadows[i].inset) try paint_shadow.paintInsetShadow(allocator, canvas, placed.rect, placed.radii, widths, box.shadows[i], options);
    }
    try paint_border.strokeBorder(allocator, canvas, placed.rect, placed.radii, widths, box.border_color, options);
}

/// Whether nothing shows through what is painted with this colour.
fn isOpaque(color: geometry.Color, opacity: f32) bool {
    return pixel_ops.premultiplyScaled(color, opacity)[3] == 255;
}

/// Where the background ends if a border hides its edge. Like Chrome, under the
/// middle of the border, so that it does not shine through round corners. Null
/// if it fills the whole box.
fn underBorder(box: Placed, widths: geometry.BorderWidths, opaque_border: bool) ?Placed {
    if (box.radii.isZero() or !opaque_border) return null;
    if (!(@min(widths.top, widths.right, widths.bottom, widths.left) > 0)) return null;
    const half: geometry.BorderWidths = .{ .top = widths.top / 2.0, .right = widths.right / 2.0, .bottom = widths.bottom / 2.0, .left = widths.left / 2.0 };
    const inside = box.rect.inset(half);
    if (inside.isEmpty()) return null;
    return .{ .rect = inside, .radii = box.radii.insetEdges(half.top, half.right, half.bottom, half.left, inside.w, inside.h) };
}
