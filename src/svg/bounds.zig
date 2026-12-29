const std = @import("std");
const path = @import("path.zig");
const transform = @import("transform.zig");

/// The smallest box around some points. Without any it is inside out.
pub const Box = struct {
    min_x: f32 = std.math.inf(f32),
    min_y: f32 = std.math.inf(f32),
    max_x: f32 = -std.math.inf(f32),
    max_y: f32 = -std.math.inf(f32),

    /// In double precision, which holds the distance of every two f32.
    pub fn width(self: Box) f64 {
        return @as(f64, self.max_x) - self.min_x;
    }

    pub fn height(self: Box) f64 {
        return @as(f64, self.max_y) - self.min_y;
    }

    /// Whether it has an area, however small.
    pub fn hasArea(self: Box) bool {
        const w = self.width();
        const h = self.height();
        return w > 0.0 and h > 0.0 and std.math.isFinite(w) and std.math.isFinite(h);
    }

    /// Takes in the points of a shape, moved by `mat`.
    pub fn add(self: *Box, subpaths: []const path.Subpath, mat: transform.Matrix) void {
        for (subpaths) |sp| for (sp.points) |point| {
            const p = mat.apply(point);
            self.min_x = @min(self.min_x, p.x);
            self.min_y = @min(self.min_y, p.y);
            self.max_x = @max(self.max_x, p.x);
            self.max_y = @max(self.max_y, p.y);
        };
    }

    /// From the unit square to this box, or null if it has no area.
    pub fn fromUnit(self: Box) ?transform.Matrix {
        if (!self.hasArea()) return null;
        const w: f32 = @floatCast(self.width());
        const h: f32 = @floatCast(self.height());
        if (!(std.math.isFinite(w) and std.math.isFinite(h))) return null;
        return .{ .a = w, .d = h, .e = self.min_x, .f = self.min_y };
    }
};
