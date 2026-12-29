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
    /// From the space of the gradient to pixels. One matrix, so that the way
    /// back is rounded once and not at every step.
    to_pixels: transform.Wide,

    /// Null if the gradient paints nothing: without stops, or in units of a box
    /// without area, which has none. `mat` leads from user space to pixels. A
    /// transform without a way back is left out.
    pub fn init(g: *const svg.Gradient, viewport: svg.Size, mat: transform.Matrix, shape_box: Box) ?Sampler {
        if (g.stops.len == 0) return null;
        const by_box = g.units == .object_bounding_box;
        if (by_box and !shape_box.hasArea()) return null;
        const reference: svg.Size = if (by_box) .unit else viewport;
        var to_pixels: transform.Wide = mat.wide() orelse .{};
        // The box spans the unit square.
        if (by_box) if (transform.Wide.of(shape_box.width(), 0.0, 0.0, shape_box.height(), shape_box.min_x, shape_box.min_y)) |box| {
            to_pixels = to_pixels.after(box) orelse to_pixels;
        };
        if (g.transform.wide()) |own| to_pixels = to_pixels.after(own) orelse to_pixels;
        return .{
            .stops = g.stops,
            .spread = g.spread,
            .geometry = switch (g.kind) {
                .linear => .linear(g, reference),
                .radial => .radial(g, reference),
            },
            .to_pixels = to_pixels,
        };
    }

    pub fn at(self: *const Sampler, dev_x: f32, dev_y: f32) svg.Color {
        const place = self.to_pixels.undo(dev_x, dev_y);
        const offset = self.geometry.offset(.{ .x = place[0], .y = place[1] }) orelse return stopColor(self.stops[self.stops.len - 1]);
        // A period begins at a whole number, and just before it lies the other end.
        const whole = @round(offset);
        const raw_t = if (self.meets(offset, whole, offset, dev_x, dev_y)) whole else offset;
        const t = switch (self.spread) {
            .pad => raw_t,
            .repeat => raw_t - @floor(raw_t),
            .reflect => blk: {
                const m = raw_t - 2.0 * @floor(raw_t * 0.5);
                break :blk if (m <= 1.0) m else 2.0 - m;
            },
        };
        return self.colorAt(t, offset, dev_x, dev_y);
    }

    /// Whether `t` is `edge`, or only misses it by rounding. That is as large as it
    /// was for `offset`, from which `t` comes: whole periods less do not lessen it.
    fn meets(self: *const Sampler, t: f64, edge: f64, offset: f64, dev_x: f64, dev_y: f64) bool {
        const miss = @abs(t - edge);
        // Few pixels are this close, and none further away counts.
        if (miss == 0.0 or !(miss < 1e-9)) return miss == 0.0;
        const terms = self.to_pixels.terms(dev_x, dev_y);
        return miss <= 4.0 * std.math.floatEps(f64) * self.geometry.terms(.{ .x = terms[0], .y = terms[1] }, @abs(offset));
    }

    /// The color at `t`: the first stop before all of them, the last one after them,
    /// at the offset that several share, and where `t` has no order. In double
    /// precision up to the place between two stops: rounded to single, `t` could end
    /// up on the other side of one.
    fn colorAt(self: *const Sampler, t: f64, offset: f64, dev_x: f64, dev_y: f64) svg.Color {
        const stops = self.stops;
        if (t < stops[0].offset and !self.meets(t, stops[0].offset, offset, dev_x, dev_y)) return stopColor(stops[0]);
        for (stops[0 .. stops.len - 1], stops[1..]) |s0, s1| {
            if (!(t < s1.offset) or self.meets(t, s1.offset, offset, dev_x, dev_y)) continue;
            // Below zero just before a stop that `t` passed for.
            const u: f32 = @floatCast(std.math.clamp((t - s0.offset) / (s1.offset - s0.offset), 0.0, 1.0));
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
};

const Point = struct {
    x: f64,
    y: f64,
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

    /// How large the terms are that `offset` adds up, for a point whose own are
    /// `p` and whose offset has the size `t`. Its rounding is relative to them.
    fn terms(self: Geometry, p: Point, t: f64) f64 {
        switch (self) {
            .degenerate => return 0.0,
            .line => |l| {
                const dx = @abs(l.dx);
                const dy = @abs(l.dy);
                const x = @abs(l.x);
                const y = @abs(l.y);
                const sum = (p.x + x) * dx + (p.y + y) * dy;
                // `dx` and `dy` are differences too, and rounded as their ends are.
                // That changes the offset in proportion to itself.
                const ends = (x + dx) * dx + (y + dy) * dy;
                return (sum + ends * t) / l.square;
            },
            .circle => |c| return (p.x + @abs(c.x) + p.y + @abs(c.y)) / c.r,
            .focal => |f| {
                // Offsets grow fastest where the circles lie closest together.
                const distance = @sqrt(f.cx * f.cx + f.cy * f.cy);
                const r = @sqrt(f.inner + distance * distance);
                return (p.x + @abs(f.fx) + p.y + @abs(f.fy)) * (r + distance) / f.inner;
            },
        }
    }
};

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
