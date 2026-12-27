//! CSS `linear-gradient(...)`.

const std = @import("std");
const geometry = @import("geometry.zig");
const gradient_stops = @import("gradient_stops.zig");
const value_tokens = @import("value_tokens.zig");

const max_stops = gradient_stops.max_stops;
const Color = geometry.Color;
const ColorStop = gradient_stops.ColorStop;
const ResolvedStop = gradient_stops.ResolvedStop;
const LengthContext = value_tokens.LengthContext;

/// Direction of a CSS `linear-gradient(...)`.
pub const Direction = union(enum) {
    /// CSS angle in radians: `0` = to top, `pi/2` = to right, `pi` = to bottom, `3*pi/2` = to left.
    angle_rad: f32,
    /// Corner keyword (`to top right`, etc.), resolved against box aspect ratio per CSS Images 3 §3.2.1.
    to_corner: Corner,

    pub const Corner = enum {
        top_right,
        bottom_right,
        bottom_left,
        top_left,
    };

    /// Computes unit direction vector `(dx, dy)` in screen coordinates (`+x` right, `+y` down)
    /// and total gradient line length `L` across a box of size `w x h`.
    pub fn resolveAxis(self: Direction, w: f32, h: f32) struct { dx: f32, dy: f32, length: f32 } {
        var dx: f32 = 0.0;
        var dy: f32 = 1.0;
        switch (self) {
            .angle_rad => |a| {
                // Like Chrome, along the sides exactly: the sine of pi as an f32
                // is not zero, and would tilt a hard stop.
                if (wholeQuarters(a)) |quarters| {
                    dx = switch (quarters) {
                        1, -3 => 1.0,
                        -1, 3 => -1.0,
                        else => 0.0,
                    };
                    dy = switch (quarters) {
                        0, 4, -4 => -1.0,
                        2, -2 => 1.0,
                        else => 0.0,
                    };
                } else {
                    dx = @sin(a);
                    dy = -@cos(a);
                }
            },
            .to_corner => |c| {
                const hyp = @sqrt(w * w + h * h);
                if (hyp > 1e-6) {
                    const ux = h / hyp;
                    const uy = w / hyp;
                    switch (c) {
                        .top_right => {
                            dx = ux;
                            dy = -uy;
                        },
                        .bottom_right => {
                            dx = ux;
                            dy = uy;
                        },
                        .bottom_left => {
                            dx = -ux;
                            dy = uy;
                        },
                        .top_left => {
                            dx = -ux;
                            dy = -uy;
                        },
                    }
                }
            },
        }
        const length = @abs(w * dx) + @abs(h * dy);
        return .{ .dx = dx, .dy = dy, .length = length };
    }
};

/// The quarter turns that `a` is the nearest f32 to, within one turn either way.
/// The parser takes whole turns off, where the number is still exact.
fn wholeQuarters(a: f32) ?i32 {
    var quarters: i32 = -4;
    while (quarters <= 4) : (quarters += 1) {
        if (a == radians(@floatFromInt(quarters), 4)) return quarters;
    }
    return null;
}

/// `v` as an angle of which `turn` make a turn.
fn radians(v: f32, turn: f64) f32 {
    return @floatCast(@as(f64, v) / turn * (2.0 * std.math.pi));
}

/// Parsed, bounded CSS `linear-gradient(...)` or `repeating-linear-gradient(...)`.
pub const LinearGradient = struct {
    direction: Direction = .{ .angle_rad = std.math.pi },
    repeating: bool = false,
    stops: [max_stops]ColorStop = gradient_stops.unset,
    stop_count: u8 = 0,

    pub fn init(direction: Direction, stops: []const ColorStop) gradient_stops.StopsError!LinearGradient {
        var self: LinearGradient = .{ .direction = direction };
        self.stop_count = try gradient_stops.copy(stops, &self.stops);
        return self;
    }

    /// Resolves stop positions against the gradient line length `line_len`.
    pub fn resolveStops(self: *const LinearGradient, line_len: f32, out: *[max_stops]ResolvedStop) usize {
        return gradient_stops.resolve(self.stops[0..@min(self.stop_count, max_stops)], line_len, out);
    }
};

/// Parses the first `linear-gradient(...)` or `repeating-linear-gradient(...)` in a CSS
/// `background-image` (or `background`) property value.
pub fn parseLinearGradient(raw: []const u8, current_color: Color, len_ctx: LengthContext) ?LinearGradient {
    const call = gradient_stops.findCall(raw, "linear-gradient(") orelse return null;
    return parseGradientArgs(call.inner, call.repeating, current_color, len_ctx);
}

/// Parses what is between the parentheses.
pub fn parseGradientArgs(inner: []const u8, repeating: bool, current_color: Color, len_ctx: LengthContext) ?LinearGradient {
    var parts: [max_stops + 1][]const u8 = undefined;
    const count = value_tokens.splitCommas(inner, &parts) orelse return null;
    // CSS default: `to bottom` (180deg)
    var grad: LinearGradient = .{ .repeating = repeating };
    var first: usize = 0;
    if (parseDirection(parts[0])) |direction| {
        grad.direction = direction;
        first = 1;
    }
    grad.stop_count = gradient_stops.parseStops(parts[first..count], current_color, len_ctx, &grad.stops) orelse return null;
    return grad;
}

fn parseDirection(raw: []const u8) ?Direction {
    const s = value_tokens.trim(raw);
    if (s.len == 0) return null;

    // `to <side-or-corner>`
    if (std.ascii.startsWithIgnoreCase(s, "to")) {
        if (s.len > 2 and value_tokens.isSpace(s[2])) {
            const rest = value_tokens.trim(s[2..]);
            var it = std.mem.tokenizeAny(u8, rest, " \t\n\r\x0c");
            const k1 = it.next() orelse return null;
            const k2 = it.next();
            if (it.next() != null) return null;

            var horiz: i8 = 0; // -1 left, +1 right
            var vert: i8 = 0; // -1 top, +1 bottom

            if (!applySideKeyword(k1, &horiz, &vert)) return null;
            if (k2) |kw2| {
                if (!applySideKeyword(kw2, &horiz, &vert)) return null;
            }

            if (horiz == 0 and vert == -1) return .{ .angle_rad = 0.0 };
            if (horiz == 1 and vert == 0) return .{ .angle_rad = std.math.pi * 0.5 };
            if (horiz == 0 and vert == 1) return .{ .angle_rad = std.math.pi };
            if (horiz == -1 and vert == 0) return .{ .angle_rad = std.math.pi * 1.5 };
            if (horiz == 1 and vert == -1) return .{ .to_corner = .top_right };
            if (horiz == 1 and vert == 1) return .{ .to_corner = .bottom_right };
            if (horiz == -1 and vert == 1) return .{ .to_corner = .bottom_left };
            if (horiz == -1 and vert == -1) return .{ .to_corner = .top_left };
            return null;
        }
    }

    // Angle (`deg`, `rad`, `grad`, `turn`, or bare `0`).
    if (parseAngleRad(s)) |rad| {
        return .{ .angle_rad = rad };
    }
    return null;
}

fn applySideKeyword(kw: []const u8, horiz: *i8, vert: *i8) bool {
    if (std.ascii.eqlIgnoreCase(kw, "top")) {
        if (vert.* != 0) return false;
        vert.* = -1;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(kw, "bottom")) {
        if (vert.* != 0) return false;
        vert.* = 1;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(kw, "left")) {
        if (horiz.* != 0) return false;
        horiz.* = -1;
        return true;
    }
    if (std.ascii.eqlIgnoreCase(kw, "right")) {
        if (horiz.* != 0) return false;
        horiz.* = 1;
        return true;
    }
    return false;
}

/// Null for what is no angle. Only zero may be without a unit.
fn parseAngleRad(s: []const u8) ?f32 {
    if (std.mem.eql(u8, s, "0")) return 0.0;
    if (value_tokens.numberBefore(f32, s, "deg")) |v| return withinTurn(v, 360);
    if (value_tokens.numberBefore(f32, s, "grad")) |v| return withinTurn(v, 400);
    if (value_tokens.numberBefore(f32, s, "turn")) |v| return withinTurn(v, 1);
    if (value_tokens.numberBefore(f32, s, "rad")) |v| return if (std.math.isFinite(v)) v else null;
    return null;
}

/// Radians, without whole turns. The remainder is exact.
fn withinTurn(v: f32, turn: f32) ?f32 {
    return if (std.math.isFinite(v)) radians(@rem(v, turn), turn) else null;
}
