//! The colour stops of a gradient: as written, and in order along its line.

const std = @import("std");
const geometry = @import("geometry.zig");
const value_tokens = @import("value_tokens.zig");

const Color = geometry.Color;
const LengthContext = value_tokens.LengthContext;

pub const max_stops: usize = 64;
pub const max_gradient_input_bytes: usize = 16 * 1024;

pub const StopsError = error{ TooFewStops, TooManyStops };

pub const StopPosition = union(enum) {
    auto,
    percent: f32,
    px: f32,
};

pub const ColorStop = struct {
    color: Color,
    pos: StopPosition = .auto,
};

pub const ResolvedStop = struct {
    color: Color,
    t: f32,
};

/// Stops that nobody has set, for a count that somebody has set nevertheless.
pub const unset: [max_stops]ColorStop = @splat(.{ .color = .transparent });

pub fn copy(stops: []const ColorStop, out: *[max_stops]ColorStop) StopsError!u8 {
    if (stops.len < 2) return error.TooFewStops;
    if (stops.len > max_stops) return error.TooManyStops;
    @memcpy(out[0..stops.len], stops);
    return @intCast(stops.len);
}

/// Positions as parts of the gradient line, which is `line_len` pixels long, per
/// CSS Images 3 §3.4.3. A position that is no finite number counts as missing.
pub fn resolve(stops: []const ColorStop, line_len: f32, out: *[max_stops]ResolvedStop) usize {
    const n = @min(stops.len, max_stops);
    if (n == 0) return 0;

    var specified: [max_stops]bool = @splat(false);
    for (stops[0..n], out[0..n], specified[0..n]) |stop, *to, *known| {
        const t: f32 = switch (stop.pos) {
            .auto => std.math.nan(f32),
            .percent => |p| p / 100.0,
            .px => |px| if (line_len > 1e-6) px / line_len else px * 0.0,
        };
        known.* = !std.math.isNan(t) and switch (stop.pos) {
            .auto => false,
            inline else => |v| std.math.isFinite(v),
        };
        to.* = .{ .color = stop.color, .t = if (known.*) std.math.clamp(t, -farthest, farthest) else 0.0 };
    }

    // Step 1: Default first stop to 0% and last stop to 100%.
    specified[0] = true;
    if (n > 1 and !specified[n - 1]) {
        out[n - 1].t = 1.0;
        specified[n - 1] = true;
    }

    // Step 2: Clamp specified stops to be monotonically non-decreasing.
    var max_so_far: f32 = out[0].t;
    for (out[1..n], specified[1..n]) |*stop, known| if (known) {
        max_so_far = @max(max_so_far, stop.t);
        stop.t = max_so_far;
    };

    // Step 3: Evenly space any unspecified runs between surrounding specified stops.
    var start: usize = 1;
    while (start < n) : (start += 1) {
        if (specified[start]) continue;
        var end = start + 1;
        while (!specified[end]) end += 1;
        const before = out[start - 1].t;
        const after = out[end].t;
        const parts: f32 = @floatFromInt(end - (start - 1));
        for (out[start..end], 1..) |*stop, k| {
            stop.t = before + (after - before) * (@as(f32, @floatFromInt(k)) / parts);
        }
        start = end;
    }
    return n;
}

/// Positions beyond this are moved here, so that sums of them stay finite.
const farthest = 1e30;

pub const Call = struct {
    /// Where it starts.
    at: usize,
    repeating: bool,
    inner: []const u8,
};

/// The first call of `name`, which ends with a parenthesis, or of `repeating-` and `name`.
pub fn findCall(raw: []const u8, comptime name: []const u8) ?Call {
    if (raw.len > max_gradient_input_bytes) return null;
    const prefix = "repeating-";
    for (0..raw.len) |i| {
        if (i > 0 and isIdentChar(raw[i - 1])) continue;
        const repeating = std.ascii.startsWithIgnoreCase(raw[i..], prefix ++ name);
        if (!repeating and !std.ascii.startsWithIgnoreCase(raw[i..], name)) continue;
        const start = i + name.len + if (repeating) prefix.len else 0;
        var depth: usize = 1;
        for (raw[start..], start..) |c, end| {
            if (c == '(') depth += 1;
            if (c == ')') depth -= 1;
            if (depth == 0) return .{ .at = i, .repeating = repeating, .inner = raw[start..end] };
        }
        return null;
    }
    return null;
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
}

/// Parses `<color> [<position> [<position>]?]?` for each part. A colour with two
/// positions makes two stops. Null for less than two stops or too many.
pub fn parseStops(parts: []const []const u8, current_color: Color, len_ctx: LengthContext, out: *[max_stops]ColorStop) ?u8 {
    var count: usize = 0;
    for (parts) |part| {
        var tokens: [3][]const u8 = undefined;
        const n = value_tokens.splitSpaces(part, &tokens) orelse return null;
        if (n == 0) return null;
        const color = value_tokens.parseColor(tokens[0], current_color) orelse return null;
        const stops = @max(1, n - 1);
        if (count + stops > max_stops) return null;
        for (out[count..][0..stops], 1..) |*stop, i| {
            stop.* = .{ .color = color, .pos = if (i < n) parsePosition(tokens[i], len_ctx) orelse return null else .auto };
        }
        count += stops;
    }
    return if (count < 2) null else @intCast(count);
}

fn parsePosition(tok: []const u8, len_ctx: LengthContext) ?StopPosition {
    return switch (value_tokens.parseLength(tok, len_ctx) orelse return null) {
        .percent => |v| .{ .percent = v },
        .px => |v| .{ .px = v },
    };
}
