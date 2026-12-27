//! Splitting and reading CSS values: numbers, lengths and colours.

const std = @import("std");
const geometry = @import("geometry.zig");
const named_colors = @import("named_colors.zig");

const Color = geometry.Color;

/// What relative lengths refer to.
pub const LengthContext = struct {
    em_px: f32 = 16,
    rem_px: f32 = 16,
    viewport_width: f32 = 1280,
    viewport_height: f32 = 720,
};

pub const Length = union(enum) {
    percent: f32,
    px: f32,
};

pub fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\x0c';
}

pub fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\n\r\x0c");
}

/// The parts between commas that are in no parentheses. Null if one is empty,
/// if the parentheses do not match, or if there are more than fit into `out`.
pub fn splitCommas(s: []const u8, out: [][]const u8) ?usize {
    var count: usize = 0;
    var depth: usize = 0;
    var start: usize = 0;
    for (0..s.len + 1) |i| {
        if (i < s.len) switch (s[i]) {
            '(' => depth += 1,
            ')' => depth = std.math.sub(usize, depth, 1) catch return null,
            else => {},
        };
        if (i < s.len and (s[i] != ',' or depth != 0)) continue;
        const part = trim(s[start..i]);
        if (depth != 0 or part.len == 0 or count == out.len) return null;
        out[count] = part;
        count += 1;
        start = i + 1;
    }
    return count;
}

/// The parts between white space that is in no parentheses. Null if the
/// parentheses do not match, or if there are more than fit into `out`.
pub fn splitSpaces(s: []const u8, out: [][]const u8) ?usize {
    var count: usize = 0;
    var i: usize = 0;
    while (true) {
        while (i < s.len and isSpace(s[i])) i += 1;
        if (i == s.len) return count;
        if (count == out.len) return null;
        const start = i;
        var depth: usize = 0;
        while (i < s.len and (depth > 0 or !isSpace(s[i]))) : (i += 1) switch (s[i]) {
            '(' => depth += 1,
            ')' => depth = std.math.sub(usize, depth, 1) catch return null,
            else => {},
        };
        if (depth != 0) return null;
        out[count] = s[start..i];
        count += 1;
    }
}

/// A CSS number. Null for what only Zig takes for one, such as `0x1`, `1_0`,
/// `1.` or `inf`, and for numbers that are too large.
pub fn parseNumber(comptime T: type, s: []const u8) ?T {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    const whole = digits(s, &i);
    if (i < s.len and s[i] == '.') {
        i += 1;
        if (digits(s, &i) == 0) return null;
    } else if (whole == 0) return null;
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        if (digits(s, &i) == 0) return null;
    }
    if (i != s.len) return null;
    const v = std.fmt.parseFloat(T, s) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

fn digits(s: []const u8, i: *usize) usize {
    const start = i.*;
    while (i.* < s.len and std.ascii.isDigit(s[i.*])) i.* += 1;
    return i.* - start;
}

/// The number before `unit`, or null if `s` does not end with it.
pub fn numberBefore(comptime T: type, s: []const u8, unit: []const u8) ?T {
    if (!std.ascii.endsWithIgnoreCase(s, unit)) return null;
    return parseNumber(T, s[0 .. s.len - unit.len]);
}

/// A length or percentage. Only zero may be without a unit.
pub fn parseLength(raw: []const u8, ctx: LengthContext) ?Length {
    const s = trim(raw);
    if (parseNumber(f32, s)) |v| return if (v == 0) .{ .px = 0 } else null;
    if (numberBefore(f32, s, "%")) |v| return .{ .percent = v };
    const units = [_]struct { []const u8, f32 }{
        .{ "px", 1 },
        // Before `em`, which it ends with.
        .{ "rem", ctx.rem_px },
        .{ "em", ctx.em_px },
        .{ "vw", ctx.viewport_width },
        .{ "vh", ctx.viewport_height },
        .{ "pt", 96.0 / 72.0 },
        .{ "pc", 16 },
        .{ "in", 96 },
        .{ "cm", 96.0 / 2.54 },
        .{ "mm", 96.0 / 25.4 },
    };
    for (units) |unit| {
        if (!std.ascii.endsWithIgnoreCase(s, unit[0])) continue;
        const v = numberBefore(f32, s, unit[0]) orelse return null;
        const is_percent = unit[0][0] == 'v';
        const px = (if (is_percent) v / 100.0 else v) * unit[1];
        return if (std.math.isFinite(px)) .{ .px = px } else null;
    }
    return null;
}

/// An angle in degrees: `deg`, `grad`, `rad`, `turn`.
fn parseAngle(s: []const u8) ?f64 {
    if (numberBefore(f64, s, "deg")) |v| return v;
    if (numberBefore(f64, s, "grad")) |v| return v * 0.9;
    if (numberBefore(f64, s, "rad")) |v| return v * (180.0 / std.math.pi);
    if (numberBefore(f64, s, "turn")) |v| return v * 360.0;
    return null;
}

/// `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `hsl()`, names,
/// `transparent` and `currentcolor`.
pub fn parseColor(raw: []const u8, current_color: Color) ?Color {
    const s = trim(raw);
    if (std.ascii.eqlIgnoreCase(s, "transparent")) return .transparent;
    if (std.ascii.eqlIgnoreCase(s, "currentcolor")) return current_color;
    if (std.mem.startsWith(u8, s, "#")) return parseHex(s[1..]);
    if (inside(s, "rgb(") orelse inside(s, "rgba(")) |args| return parseRgb(args);
    if (inside(s, "hsl(") orelse inside(s, "hsla(")) |args| return parseHsl(args);
    return named_colors.lookup(s);
}

fn inside(s: []const u8, start: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(s, start) or s[s.len - 1] != ')') return null;
    return s[start.len .. s.len - 1];
}

fn parseHex(s: []const u8) ?Color {
    var nibbles: [8]u8 = undefined;
    if (s.len > nibbles.len) return null;
    for (s, nibbles[0..s.len]) |c, *n| n.* = std.fmt.charToDigit(c, 16) catch return null;
    const n = nibbles;
    return switch (s.len) {
        3 => .{ .r = n[0] * 17, .g = n[1] * 17, .b = n[2] * 17 },
        4 => .{ .r = n[0] * 17, .g = n[1] * 17, .b = n[2] * 17, .a = n[3] * 17 },
        6 => .{ .r = n[0] << 4 | n[1], .g = n[2] << 4 | n[3], .b = n[4] << 4 | n[5] },
        8 => .{ .r = n[0] << 4 | n[1], .g = n[2] << 4 | n[3], .b = n[4] << 4 | n[5], .a = n[6] << 4 | n[7] },
        else => null,
    };
}

/// Three channels and perhaps an alpha: `a, b, c, d` or `a b c / d`.
const Channels = struct {
    values: [4][]const u8,
    count: usize,
    commas: bool,

    fn split(raw: []const u8) ?Channels {
        var self: Channels = .{ .values = undefined, .count = 0, .commas = std.mem.findScalar(u8, raw, ',') != null };
        if (self.commas) {
            self.count = splitCommas(raw, &self.values) orelse return null;
            return if (self.count >= 3) self else null;
        }
        const slash = std.mem.findScalar(u8, raw, '/');
        if (splitSpaces(raw[0 .. slash orelse raw.len], self.values[0..3]) != 3) return null;
        self.count = 3;
        if (slash) |at| {
            if (splitSpaces(raw[at + 1 ..], self.values[3..]) != 1) return null;
            self.count = 4;
        }
        return self;
    }

    fn isNone(self: *const Channels, i: usize) bool {
        return !self.commas and std.ascii.eqlIgnoreCase(self.values[i], "none");
    }

    /// Between 0 and 1, which the number `full` or 100% stands for.
    fn unit(self: *const Channels, i: usize, full: f64) ?f64 {
        if (self.isNone(i)) return 0;
        const v = if (numberBefore(f64, self.values[i], "%")) |p| p / 100.0 else (parseNumber(f64, self.values[i]) orelse return null) / full;
        return std.math.clamp(v, 0, 1);
    }

    fn alpha(self: *const Channels) ?f64 {
        return if (self.count == 4) self.unit(3, 1) else 1;
    }
};

fn toByte(v: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255.0));
}

fn parseRgb(raw: []const u8) ?Color {
    const c = Channels.split(raw) orelse return null;
    return .{
        .r = toByte(c.unit(0, 255) orelse return null),
        .g = toByte(c.unit(1, 255) orelse return null),
        .b = toByte(c.unit(2, 255) orelse return null),
        .a = toByte(c.alpha() orelse return null),
    };
}

fn parseHsl(raw: []const u8) ?Color {
    const channels = Channels.split(raw) orelse return null;
    const hue = channels.values[0];
    const degrees = if (channels.isNone(0)) 0 else parseNumber(f64, hue) orelse parseAngle(hue) orelse return null;
    if (channels.commas) for (channels.values[1..3]) |v| if (!std.mem.endsWith(u8, v, "%")) return null;
    const s = channels.unit(1, 100) orelse return null;
    const l = channels.unit(2, 100) orelse return null;
    const c = (1.0 - @abs(2.0 * l - 1.0)) * s;
    // `@mod` may round up to 360.
    const sixth = @mod(degrees, 360.0) / 60.0;
    const x = c * (1.0 - @abs(@mod(sixth, 2.0) - 1.0));
    const m = l - c / 2.0;
    const r, const g, const b = if (sixth < 1) .{ c, x, 0 } else if (sixth < 2) .{ x, c, 0 } else if (sixth < 3) .{ 0, c, x } else if (sixth < 4) .{ 0, x, c } else if (sixth < 5) .{ x, 0, c } else .{ c, 0, x };
    return .{ .r = toByte(r + m), .g = toByte(g + m), .b = toByte(b + m), .a = toByte(channels.alpha() orelse return null) };
}
