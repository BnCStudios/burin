const std = @import("std");
const svg = @import("svg.zig");
const transform = @import("transform.zig");
const Box = @import("bounds.zig").Box;

/// A gradient as one shape uses it, with its lengths resolved. Everything up to
/// the offset between two stops is in double precision: lengths may not fit into
/// single, and far from the start of a gradient it cannot tell pixels apart.
pub const Sampler = struct {
    stops: []const svg.GradientStop,
    spread: svg.SpreadMethod,
    geometry: Geometry,
    /// From pixels to the user space of the shape.
    to_user: ?transform.Matrix,
    /// The box that spans the unit square, for gradients in its units.
    box: ?Box,
    to_gradient: ?transform.Matrix,

    /// Null if the gradient paints nothing: without stops, or in units of a box
    /// without area, which has none.
    pub fn init(g: *const svg.Gradient, viewport: svg.Size, to_user: ?transform.Matrix, shape_box: Box) ?Sampler {
        if (g.stops.len == 0) return null;
        const by_box = g.units == .object_bounding_box;
        if (by_box and !shape_box.hasArea()) return null;
        const reference: svg.Size = if (by_box) .unit else viewport;
        return .{
            .stops = g.stops,
            .spread = g.spread,
            .geometry = switch (g.kind) {
                .linear => .linear(g, reference),
                .radial => .radial(g, reference),
            },
            .to_user = to_user,
            .box = if (by_box) shape_box else null,
            .to_gradient = g.transform.inverse(),
        };
    }

    pub fn at(self: *const Sampler, dev_x: f32, dev_y: f32) svg.Color {
        var pt: Point = .{ .x = dev_x, .y = dev_y };
        if (self.to_user) |m| pt = pt.moved(m);
        if (self.box) |b| {
            pt.x = (pt.x - b.min_x) / b.width();
            pt.y = (pt.y - b.min_y) / b.height();
        }
        if (self.to_gradient) |m| pt = pt.moved(m);

        const raw_t = self.geometry.offset(pt) orelse return stopColor(self.stops[self.stops.len - 1]);
        const t = switch (self.spread) {
            .pad => raw_t,
            .repeat => raw_t - @floor(raw_t),
            .reflect => blk: {
                const m = raw_t - 2.0 * @floor(raw_t * 0.5);
                break :blk if (m <= 1.0) m else 2.0 - m;
            },
        };
        return colorAt(self.stops, narrow(t));
    }
};

const Point = struct {
    x: f64,
    y: f64,

    fn moved(self: Point, m: transform.Matrix) Point {
        return .{
            .x = @as(f64, m.a) * self.x + @as(f64, m.c) * self.y + m.e,
            .y = @as(f64, m.b) * self.x + @as(f64, m.d) * self.y + m.f,
        };
    }
};

const Geometry = union(enum) {
    /// All of it has the color of the last stop.
    degenerate,
    /// `square` is that of the length of `dx`, `dy`, and above zero.
    line: struct { x: f64, y: f64, dx: f64, dy: f64, square: f64 },
    circle: Circle,
    /// Circles that grow from the focal point to the outer circle, whose center
    /// is at `cx`, `cy` from there. `inner` is its radius squared less the square
    /// of that distance, and above zero.
    focal: struct { fx: f64, fy: f64, cx: f64, cy: f64, inner: f64 },

    const Circle = struct { x: f64, y: f64, r: f64 };

    fn linear(g: *const svg.Gradient, reference: svg.Size) Geometry {
        const x = g.x1.of(reference.width);
        const y = g.y1.of(reference.height);
        const dx = g.x2.of(reference.width) - x;
        const dy = g.y2.of(reference.height) - y;
        const square = dx * dx + dy * dy;
        if (square == 0.0) return .degenerate;
        return .{ .line = .{ .x = x, .y = y, .dx = dx, .dy = dy, .square = square } };
    }

    fn radial(g: *const svg.Gradient, reference: svg.Size) Geometry {
        const circle: Circle = .{
            .x = g.cx.of(reference.width),
            .y = g.cy.of(reference.height),
            .r = g.r.of(reference.diagonal()),
        };
        if (!(circle.r > 0.0)) return .degenerate;
        const fx = if (g.fx) |v| v.of(reference.width) else circle.x;
        const fy = if (g.fy) |v| v.of(reference.height) else circle.y;
        if (fx == circle.x and fy == circle.y) return .{ .circle = circle };

        var from_x = fx - circle.x;
        var from_y = fy - circle.y;
        const distance = @sqrt(from_x * from_x + from_y * from_y);
        var inner = circle.r * circle.r - (from_x * from_x + from_y * from_y);
        if (inner <= 0.0) {
            // As SVG 1.1 has it, a focal point outside the circle moves to its edge.
            // A millionth of the radius within, every point has an offset.
            const farthest = circle.r * (1.0 - 1e-6);
            from_x *= farthest / distance;
            from_y *= farthest / distance;
            inner = circle.r * circle.r - (from_x * from_x + from_y * from_y);
        }
        // Not finite, or a radius whose square is.
        if (!(inner > 0.0 and std.math.isFinite(inner))) return .{ .circle = circle };
        return .{ .focal = .{ .fx = circle.x + from_x, .fy = circle.y + from_y, .cx = -from_x, .cy = -from_y, .inner = inner } };
    }

    /// Where `p` lies between the start, 0, and the end, 1. Null for the last stop.
    fn offset(self: Geometry, p: Point) ?f64 {
        switch (self) {
            .degenerate => return null,
            .line => |l| {
                // Rounded once, a whole number of periods is one, and does not end up
                // on the other side of the edge between two of them.
                if (l.dy == 0.0) return (p.x - l.x) / l.dx;
                if (l.dx == 0.0) return (p.y - l.y) / l.dy;
                return ((p.x - l.x) * l.dx + (p.y - l.y) * l.dy) / l.square;
            },
            .circle => |c| {
                const dx = p.x - c.x;
                const dy = p.y - c.y;
                return @sqrt(dx * dx + dy * dy) / c.r;
            },
            .focal => |f| {
                // The positive t for which `p` is on the circle with the radius
                // t r around the point t of the way from the focus to the center.
                const dx = p.x - f.fx;
                const dy = p.y - f.fy;
                const along = dx * f.cx + dy * f.cy;
                const square = dx * dx + dy * dy;
                if (square == 0.0) return 0.0;
                const root = @sqrt(along * along + f.inner * square);
                // Both are the same number. Neither subtracts near values.
                return if (along > 0.0) square / (along + root) else (root - along) / f.inner;
            },
        }
    }
};

/// The nearest finite single.
fn narrow(t: f64) f32 {
    const most = std.math.floatMax(f32);
    return @floatCast(std.math.clamp(t, -most, most));
}

/// The color at `t`: the first stop before all of them, the last one after them,
/// at the offset that several share, and where `t` has no order.
fn colorAt(stops: []const svg.GradientStop, t: f32) svg.Color {
    if (t < stops[0].offset) return stopColor(stops[0]);
    for (stops[0 .. stops.len - 1], stops[1..]) |s0, s1| {
        if (!(t < s1.offset)) continue;
        const u = (t - s0.offset) / (s1.offset - s0.offset);
        const c0 = stopColor(s0);
        const c1 = stopColor(s1);
        return .{
            .r = lerpU8(c0.r, c1.r, u),
            .g = lerpU8(c0.g, c1.g, u),
            .b = lerpU8(c0.b, c1.b, u),
            .a = lerpU8(c0.a, c1.a, u),
        };
    }
    return stopColor(stops[stops.len - 1]);
}

fn stopColor(s: svg.GradientStop) svg.Color {
    return .{
        .r = s.color.r,
        .g = s.color.g,
        .b = s.color.b,
        .a = svg.toByte(@as(f32, @floatFromInt(s.color.a)) * s.opacity),
    };
}

fn lerpU8(a: u8, b: u8, t: f32) u8 {
    const fa: f32 = @floatFromInt(a);
    const fb: f32 = @floatFromInt(b);
    return svg.toByte(fa + (fb - fa) * t);
}
