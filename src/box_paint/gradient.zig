//! Any CSS gradient.

const geometry = @import("geometry.zig");
const gradient_stops = @import("gradient_stops.zig");
const linear_gradient = @import("linear_gradient.zig");
const radial_gradient = @import("radial_gradient.zig");
const value_tokens = @import("value_tokens.zig");

pub const Gradient = union(enum) {
    linear: linear_gradient.LinearGradient,
    radial: radial_gradient.RadialGradient,
};

/// Parses the first `linear-gradient(...)` or `radial-gradient(...)`, repeating or not, in a
/// CSS `background-image` (or `background`) property value.
pub fn parseGradient(raw: []const u8, current_color: geometry.Color, len_ctx: value_tokens.LengthContext) ?Gradient {
    const linear = gradient_stops.findCall(raw, "linear-gradient(");
    const radial = gradient_stops.findCall(raw, "radial-gradient(");
    if (linear) |l| if (radial == null or l.at < radial.?.at) {
        return .{ .linear = linear_gradient.parseGradientArgs(l.inner, l.repeating, current_color, len_ctx) orelse return null };
    };
    const r = radial orelse return null;
    return .{ .radial = radial_gradient.parseRadialGradientArgs(r.inner, r.repeating, current_color, len_ctx) orelse return null };
}
