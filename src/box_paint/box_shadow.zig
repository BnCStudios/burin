//! CSS `box-shadow`.

const std = @import("std");
const geometry = @import("geometry.zig");
const value_tokens = @import("value_tokens.zig");

const Color = geometry.Color;
const LengthContext = value_tokens.LengthContext;

pub const max_shadows_per_node: usize = 16;
pub const max_shadow_input_bytes: usize = 16 * 1024;
pub const max_shadow_blur_px: f32 = 128.0;
pub const max_shadow_spread_px: f32 = 256.0;
pub const max_shadow_offset_px: f32 = 2048.0;

/// A single parsed CSS `box-shadow` layer (outer or inset).
pub const BoxShadow = struct {
    offset_x: f32 = 0.0,
    offset_y: f32 = 0.0,
    blur_radius: f32 = 0.0,
    spread_radius: f32 = 0.0,
    color: Color = Color.black,
    inset: bool = false,

    /// Whether every number makes sense; other shadows are not painted.
    pub fn isValid(self: BoxShadow) bool {
        return std.math.isFinite(self.offset_x) and std.math.isFinite(self.offset_y) and
            std.math.isFinite(self.blur_radius) and self.blur_radius >= 0.0 and std.math.isFinite(self.spread_radius);
    }
};

/// Parses a CSS `box-shadow` value into `out` (returns layer count, 0 on `none` or invalid).
pub fn parseBoxShadow(raw: []const u8, current_color: Color, len_ctx: LengthContext, out: *[max_shadows_per_node]BoxShadow) usize {
    if (raw.len > max_shadow_input_bytes) return 0;
    const trimmed = value_tokens.trim(raw);
    if (trimmed.len == 0 or std.ascii.eqlIgnoreCase(trimmed, "none")) return 0;
    var layers: [max_shadows_per_node][]const u8 = undefined;
    const count = value_tokens.splitCommas(trimmed, &layers) orelse return 0;
    for (layers[0..count], out[0..count]) |layer, *shadow| {
        shadow.* = parseSingleShadow(layer, current_color, len_ctx) orelse return 0;
    }
    return count;
}

fn parseSingleShadow(raw: []const u8, current_color: Color, len_ctx: LengthContext) ?BoxShadow {
    var tokens: [8][]const u8 = undefined;
    const tok_count = value_tokens.splitSpaces(raw, &tokens) orelse return null;
    if (tok_count < 2) return null;

    var inset = false;
    var has_color = false;
    var color = current_color;
    var lengths: [4]f32 = .{ 0.0, 0.0, 0.0, 0.0 };
    var len_count: usize = 0;
    var in_lengths = false;
    var finished_lengths = false;

    for (tokens[0..tok_count]) |tok| {
        if (std.ascii.eqlIgnoreCase(tok, "inset")) {
            if (inset) return null;
            if (in_lengths) finished_lengths = true;
            inset = true;
            continue;
        }
        if (parseShadowLength(tok, len_ctx)) |px| {
            if (finished_lengths or len_count >= 4) return null;
            in_lengths = true;
            lengths[len_count] = px;
            len_count += 1;
            continue;
        }
        if (value_tokens.parseColor(tok, current_color)) |c| {
            if (has_color) return null;
            if (in_lengths) finished_lengths = true;
            has_color = true;
            color = c;
            continue;
        }
        return null;
    }

    if (len_count < 2) return null;
    // CSS Backgrounds & Borders 3: negative blur-radius is invalid.
    if (len_count >= 3 and lengths[2] < 0.0) return null;

    return .{
        .offset_x = std.math.clamp(lengths[0], -max_shadow_offset_px, max_shadow_offset_px),
        .offset_y = std.math.clamp(lengths[1], -max_shadow_offset_px, max_shadow_offset_px),
        .blur_radius = if (len_count >= 3) std.math.clamp(lengths[2], 0.0, max_shadow_blur_px) else 0.0,
        .spread_radius = if (len_count >= 4) std.math.clamp(lengths[3], -max_shadow_spread_px, max_shadow_spread_px) else 0.0,
        .color = color,
        .inset = inset,
    };
}

fn parseShadowLength(tok: []const u8, len_ctx: LengthContext) ?f32 {
    return switch (value_tokens.parseLength(tok, len_ctx) orelse return null) {
        .percent => null,
        .px => |v| v,
    };
}
