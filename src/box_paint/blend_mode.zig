//! The separable blend modes that `pixel_ops.blend` knows.

const std = @import("std");
const value_tokens = @import("value_tokens.zig");

pub const MixBlendMode = enum(u8) {
    normal,
    multiply,
    screen,
    overlay,
    darken,
    lighten,
};

/// `normal` for anything else.
pub fn parseMixBlendMode(raw: []const u8) MixBlendMode {
    const s = value_tokens.trim(raw);
    inline for (@typeInfo(MixBlendMode).@"enum".field_names) |name| {
        if (std.ascii.eqlIgnoreCase(s, name)) return @field(MixBlendMode, name);
    }
    return .normal;
}
