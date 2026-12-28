//! Gradient colours with the ordered dither and the single-precision
//! arithmetic of Skia's raster pipeline.
//!
//! Derived from Skia (SkRasterPipeline_opts.h, SkGradientShaderBase.cpp),
//! Copyright 2018 Google Inc.; see skia.LICENSE beside this file.

const std = @import("std");
const geometry = @import("geometry.zig");
const gradient_stops = @import("gradient_stops.zig");
const pixel_ops = @import("pixel_ops.zig");

const Vec = @Vector(4, f32);
const Rgba = pixel_ops.Rgba;

pub const Shader = struct {
    /// `t` at a point, for a linear gradient `x * ax + y * ay + base`, for a
    /// radial one the length of (x * ax + cx, y * ay + cy).
    ax: f32,
    ay: f32,
    base: [2]f32,
    radial: bool,
    repeating: bool,
    first: f32,
    last: f32,
    segments: [gradient_stops.max_stops + 1]Segment = undefined,
    len: usize = 0,
    opacity: f32,
    /// Whether a stop is transparent. Where the gradient is, it must not touch
    /// the pixel, because a surface may not keep the colour of a nearly clear one.
    clears: bool,

    /// The premultiplied colour is `factor * t + bias` from `start` on.
    const Segment = struct {
        start: f32,
        factor: Vec,
        bias: Vec,
    };

    pub const Line = struct { ax: f32, ay: f32, base: [2]f32, radial: bool };

    pub fn init(line: Line, repeating: bool, stops: []const gradient_stops.ResolvedStop, opacity: f32) Shader {
        std.debug.assert(stops.len >= 2 and stops.len <= gradient_stops.max_stops);
        var self: Shader = .{
            .ax = line.ax,
            .ay = line.ay,
            .base = line.base,
            .radial = line.radial,
            .repeating = repeating,
            .first = stops[0].t,
            .last = stops[stops.len - 1].t,
            .opacity = if (std.math.isNan(opacity)) 0 else std.math.clamp(opacity, 0, 1),
            .clears = for (stops) |stop| {
                if (stop.color.a == 0) break true;
            } else false,
        };
        self.append(-std.math.inf(f32), @splat(0), premultiplied(stops[0].color));
        for (stops[0 .. stops.len - 1], stops[1..]) |a, b| {
            const scale = 1.0 / (b.t - a.t);
            if (!(b.t > a.t) or !std.math.isFinite(scale)) continue;
            const left = premultiplied(a.color);
            const factor = (premultiplied(b.color) - left) * @as(Vec, @splat(scale));
            self.append(a.t, factor, left - factor * @as(Vec, @splat(a.t)));
        }
        self.append(self.last, @splat(0), premultiplied(stops[stops.len - 1].color));
        return self;
    }

    fn append(self: *Shader, start: f32, factor: Vec, bias: Vec) void {
        self.segments[self.len] = .{ .start = start, .factor = factor, .bias = bias };
        self.len += 1;
    }

    fn position(self: *const Shader, x: i32, y: i32) f32 {
        const px = @as(f32, @floatFromInt(x)) + 0.5;
        const py = @as(f32, @floatFromInt(y)) + 0.5;
        const t = if (self.radial) blk: {
            const u = px * self.ax + self.base[0];
            const v = py * self.ay + self.base[1];
            break :blk @sqrt(u * u + v * v);
        } else px * self.ax + (py * self.ay + self.base[0]);
        // Too far away to tell.
        if (!std.math.isFinite(t)) return if (self.radial) self.last else self.first;
        if (!self.repeating) return t;
        const period = self.last - self.first;
        // Chrome paints the last colour, where CSS Images 3 has an average.
        if (period <= 1e-6) return self.last;
        const turns = (t - self.first) / period;
        return self.first + (turns - @floor(turns)) * period;
    }

    fn colorAt(self: *const Shader, t: f32) Vec {
        var i: usize = 1;
        while (i < self.len and t >= self.segments[i].start) i += 1;
        const s = &self.segments[i - 1];
        return @as(Vec, @splat(t)) * s.factor + s.bias;
    }

    pub fn clear(self: *const Shader, x: i32, y: i32) bool {
        return self.opacity == 0 or (self.clears and self.colorAt(self.position(x, y))[3] <= 0);
    }

    /// The gradient over `dst` in the pixel (x, y) of the surface.
    pub fn over(self: *const Shader, dst: Rgba, x: i32, y: i32, coverage: u8) Rgba {
        var c = self.colorAt(self.position(x, y)) * @as(Vec, @splat(self.opacity));
        const nudge = dither(x, y) * (1.0 / 255.0);
        c = @max(@as(Vec, @splat(0)), @min(c + Vec{ nudge, nudge, nudge, 0 }, @as(Vec, @splat(c[3]))));
        if (coverage != 255) c *= @splat(@as(f32, @floatFromInt(coverage)) * (1.0 / 255.0));
        const d = @as(Vec, @floatFromInt(dst)) * @as(Vec, @splat(1.0 / 255.0));
        const out = d * @as(Vec, @splat(1.0 - c[3])) + c;
        const bytes = @min(@max(out, @as(Vec, @splat(0))), @as(Vec, @splat(1))) * @as(Vec, @splat(255.0));
        return @intFromFloat(bytes + @as(Vec, @splat(0.5)));
    }
};

fn premultiplied(c: geometry.Color) Vec {
    const straight = @as(Vec, @floatFromInt(@as(Rgba, .{ c.r, c.g, c.b, c.a }))) * @as(Vec, @splat(1.0 / 255.0));
    return straight * Vec{ straight[3], straight[3], straight[3], 1 };
}

/// An 8x8 ordered dither between -0.5 and 0.5.
fn dither(x: i32, y: i32) f32 {
    const X: u32 = @bitCast(x);
    const Y = X ^ @as(u32, @bitCast(y));
    const m = (Y & 1) << 5 | (X & 1) << 4 | (Y & 2) << 2 | (X & 2) << 1 | (Y & 4) >> 1 | (X & 4) >> 2;
    return @as(f32, @floatFromInt(m)) * (2.0 / 128.0) - 63.0 / 128.0;
}
