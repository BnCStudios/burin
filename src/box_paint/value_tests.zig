//! CSS values: numbers, lengths, colours, radii, shadows and gradients.

const std = @import("std");
const geometry = @import("geometry.zig");
const value_tokens = @import("value_tokens.zig");
const named_colors = @import("named_colors.zig");
const corner_radii = @import("corner_radii.zig");
const box_shadow = @import("box_shadow.zig");
const gradient = @import("gradient.zig");
const gradient_stops = @import("gradient_stops.zig");
const linear_gradient = @import("linear_gradient.zig");
const radial_gradient = @import("radial_gradient.zig");
const blend_mode = @import("blend_mode.zig");

const testing = std.testing;
const Color = geometry.Color;
const Length = value_tokens.Length;
const black = Color.black;

inline fn times(comptime text: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ text;
    return out;
}

test "numbers are those of CSS" {
    for ([_]struct { []const u8, f32 }{
        .{ "0", 0 }, .{ "-0", 0 }, .{ "+12", 12 }, .{ ".5", 0.5 }, .{ "-1.25", -1.25 }, .{ "1e3", 1000 }, .{ "2.5E-1", 0.25 }, .{ "007", 7 },
    }) |c| try testing.expectEqual(c[1], value_tokens.parseNumber(f32, c[0]).?);
    for ([_][]const u8{
        "", "+", "-", ".", "1.", "1.e3", "1e", "1e+", "--1", "0x10", "1_000", "inf", "nan", "infinity", "1e99", "1 ", " 1", "1px",
    }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expectEqual(null, value_tokens.parseNumber(f32, s));
    }
}

test "lengths have a unit, or are zero" {
    const ctx: value_tokens.LengthContext = .{ .em_px = 10, .rem_px = 20, .viewport_width = 500, .viewport_height = 300 };
    for ([_]struct { []const u8, Length }{
        .{ "0", .{ .px = 0 } },           .{ " 12px ", .{ .px = 12 } }, .{ "1.5em", .{ .px = 15 } },
        .{ "1.5rem", .{ .px = 30 } },     .{ "10VW", .{ .px = 50 } },   .{ "10vh", .{ .px = 30 } },
        .{ "-40%", .{ .percent = -40 } }, .{ "3pt", .{ .px = 4 } },     .{ "2pc", .{ .px = 32 } },
        .{ "1in", .{ .px = 96 } },        .{ "2.54cm", .{ .px = 96 } }, .{ "25.4mm", .{ .px = 96 } },
        .{ "1e2px", .{ .px = 100 } },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        const got = value_tokens.parseLength(c[0], ctx).?;
        switch (c[1]) {
            .px => |v| try testing.expectApproxEqRel(v, got.px, 1e-6),
            .percent => |v| try testing.expectEqual(v, got.percent),
        }
    }
    for ([_][]const u8{ "", "12", "px", "1 px", "1q", "0x1px", "3e38vw3", "infpx", "1e39px", "calc(1px)", "auto" }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expectEqual(null, value_tokens.parseLength(s, ctx));
    }
}

test "parts are split outside of parentheses" {
    var parts: [3][]const u8 = undefined;
    try testing.expectEqual(2, value_tokens.splitCommas(" rgb(1, 2, 3) 4px , b", &parts).?);
    try testing.expectEqualStrings("rgb(1, 2, 3) 4px", parts[0]);
    try testing.expectEqual(2, value_tokens.splitSpaces("\trgb(1, 2, 3)  4px\n", &parts).?);
    try testing.expectEqualStrings("4px", parts[1]);
    try testing.expectEqual(0, value_tokens.splitSpaces("  ", &parts).?);
    for ([_][]const u8{ "", "a,,b", "a,", ",a", "a,b,c,d", "f(a", "a)", "f(,b" }) |s| try testing.expectEqual(null, value_tokens.splitCommas(s, &parts));
    for ([_][]const u8{ "a b c d", "f(a b", "a) b" }) |s| try testing.expectEqual(null, value_tokens.splitSpaces(s, &parts));
}

test "colours" {
    const current: Color = .{ .r = 1, .g = 2, .b = 3, .a = 4 };
    for ([_]struct { []const u8, Color }{
        .{ "#1a73e8", .rgb(0x1a73e8) },
        .{ "#FA0", .rgb(0xffaa00) },
        .{ "#1238", .{ .r = 0x11, .g = 0x22, .b = 0x33, .a = 0x88 } },
        .{ "#11223344", .{ .r = 0x11, .g = 0x22, .b = 0x33, .a = 0x44 } },
        .{ "transparent", .{ .a = 0 } },
        .{ "currentColor", current },
        .{ "RebeccaPurple", .rgb(0x663399) },
        .{ "rgb(1, 2, 3)", .{ .r = 1, .g = 2, .b = 3 } },
        .{ "rgba(0,0,0,.3)", .{ .a = 77 } },
        .{ "rgb(100% 0% 50% / 50%)", .{ .r = 255, .g = 0, .b = 128, .a = 128 } },
        .{ "rgb(300 -5 none)", .{ .r = 255 } },
        .{ "hsl(120, 100%, 25%)", .rgb(0x008000) },
        .{ "hsl(200 40 60)", .{ .r = 112, .g = 167, .b = 194 } },
        .{ "hsla(-0.5turn, 100%, 50%, 0)", .{ .r = 0, .g = 255, .b = 255, .a = 0 } },
        .{ "hsl(200grad 100% 50%)", .{ .r = 0, .g = 255, .b = 255 } },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        try testing.expectEqual(c[1], value_tokens.parseColor(c[0], current).?);
    }
    for ([_][]const u8{
        "",             "#",             "#12",       "#12345",     "#123456789",     "#ggg", "notacolor",        "rgb()", "rgb(1,2)", "rgb(1 2 3 4)", "rgb(1,2,3,4,5)",
        "rgb(1 2 3 /)", "rgb(1,none,3)", "rgb(1,2,3", "hsl(1,2,3)", "hsl(red 1% 2%)", "rgb",  "hsl(1e999 1% 1%)",
    }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expectEqual(null, value_tokens.parseColor(s, current));
    }
    try testing.expectEqual(null, named_colors.lookup("lightgoldenrodyellowish"));
}

test "border-radius" {
    const parse = corner_radii.parseBorderRadiusShorthand;
    const spec = parse("1px 2px 3px / 10% 20px", .{});
    try testing.expectEqual(corner_radii.CornerSpec{ .x = .{ .value = 1 }, .y = .{ .value = 10, .is_percent = true } }, spec.tl);
    try testing.expectEqual(corner_radii.CornerSpec{ .x = .{ .value = 2 }, .y = .{ .value = 20 } }, spec.tr);
    try testing.expectEqual(corner_radii.CornerSpec{ .x = .{ .value = 3 }, .y = .{ .value = 10, .is_percent = true } }, spec.br);
    try testing.expectEqual(corner_radii.CornerSpec{ .x = .{ .value = 2 }, .y = .{ .value = 20 } }, spec.bl);
    try testing.expectEqual(corner_radii.CornerRadiiSpec.uniformPx(16), parse("1em", .{}));
    const four = parse("1px 2px 3px 4px", .{});
    try testing.expectEqual([4]f32{ 1, 2, 3, 4 }, [4]f32{ four.tl.x.value, four.tr.x.value, four.br.x.value, four.bl.y.value });
    for ([_][]const u8{ "", "4", "-1px", "1px 2px 3px 4px 5px", "1px /", "/ 1px", "1px / x", "1px / 1px / 1px", "1px, 2px" }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expect(parse(s, .{}).isZero());
    }
    try testing.expectEqual(corner_radii.CornerSpec{ .x = .{ .value = 5 }, .y = .{ .value = 6 } }, corner_radii.parseCornerRadiusValue("5px 6px", .{}));
    try testing.expect(!corner_radii.parseCornerRadiusValue("5px x", .{}).isPositive());
}

test "box-shadow" {
    var out: [box_shadow.max_shadows_per_node]box_shadow.BoxShadow = undefined;
    const parse = box_shadow.parseBoxShadow;
    try testing.expectEqual(0, parse("none", black, .{}, &out));
    try testing.expectEqual(0, parse("4px 4px -2px #000", black, .{}, &out));
    try testing.expectEqual(0, parse("4px", black, .{}, &out));
    // Only the blur has a limit.
    try testing.expectEqual(1, parse("99999px -99999px 9999px 9999px #123456", black, .{}, &out));
    try testing.expectEqual(box_shadow.BoxShadow{ .offset_x = 99999, .offset_y = -99999, .blur_radius = 256, .spread_radius = 9999, .color = .rgb(0x123456) }, out[0]);
    try testing.expectEqual(1, parse("-3e38px 3e38px 200px -3e38px", black, .{}, &out));
    try testing.expectEqual(box_shadow.BoxShadow{ .offset_x = -3e38, .offset_y = 3e38, .blur_radius = 200, .spread_radius = -3e38 }, out[0]);

    try testing.expectEqual(3, parse("inset 1px 2px, rgb(1, 2, 3) 0 1em 3px, 1px 2px 3px -4px currentcolor INSET", .rgb(0xff0000), .{}, &out));
    try testing.expectEqual(box_shadow.BoxShadow{ .offset_x = 1, .offset_y = 2, .color = .rgb(0xff0000), .inset = true }, out[0]);
    try testing.expectEqual(box_shadow.BoxShadow{ .offset_y = 16, .blur_radius = 3, .color = .rgb(0x010203) }, out[1]);
    try testing.expectEqual(box_shadow.BoxShadow{ .offset_x = 1, .offset_y = 2, .blur_radius = 3, .spread_radius = -4, .color = .rgb(0xff0000), .inset = true }, out[2]);
    for ([_][]const u8{
        "1px 2px,", "1px red 2px", "1px 2px red blue", "inset 1px 2px inset", "1px 2px 3px 4px 5px", "1% 2px", "1 2", "1px 2px foo", "red",
    }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expectEqual(0, parse(s, black, .{}, &out));
    }
    try testing.expectEqual(16, parse("0 0" ++ (comptime times(",0 0", 15)), black, .{}, &out));
    try testing.expectEqual(0, parse("0 0" ++ (comptime times(",0 0", 16)), black, .{}, &out));
}

test "linear gradients" {
    const parse = linear_gradient.parseLinearGradient;
    const diagonal = parse("linear-gradient(to top right, #ff0000 30%, #00ff00 10%, #0000ff)", black, .{}).?;
    try testing.expectEqual(linear_gradient.Direction{ .to_corner = .top_right }, diagonal.direction);
    var resolved: [gradient_stops.max_stops]gradient_stops.ResolvedStop = undefined;
    try testing.expectEqual(3, diagonal.resolveStops(100.0, &resolved));
    for ([_]f32{ 0.3, 0.3, 1 }, resolved[0..3]) |t, stop| try testing.expectApproxEqAbs(t, stop.t, 1e-4);

    for ([_]struct { []const u8, f32 }{
        .{ "linear-gradient(red, blue)", 180 },            .{ "linear-gradient(0, red, blue)", 0 },
        .{ "linear-gradient(-90deg, red, blue)", -90 },    .{ "linear-gradient(100grad, red, blue)", 90 },
        .{ "linear-gradient(1rad, red, blue)", 57.29578 }, .{ "linear-gradient(.25turn, red, blue)", 90 },
        .{ "LINEAR-GRADIENT(TO LEFT, RED, BLUE)", 270 },   .{ "url(x), linear-gradient(to top, red, blue)", 0 },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        const g = parse(c[0], black, .{}).?;
        try testing.expect(!g.repeating);
        try testing.expectApproxEqAbs(c[1], g.direction.angle_rad * 180.0 / std.math.pi, 1e-3);
    }
    const double = parse("repeating-linear-gradient(red 1px 2em, blue)", black, .{}).?;
    try testing.expect(double.repeating);
    try testing.expectEqual(3, double.stop_count);
    try testing.expectEqual(gradient_stops.StopPosition{ .px = 32 }, double.stops[1].pos);
    for ([_][]const u8{
        "linear-gradient(#ff0000)",               "linear-gradient(90deg, notacolor, #000)", "linear-gradient(unclosed",
        "linear-gradient()",                      "linear-gradient(to, red, blue)",          "linear-gradient(to top top, red, blue)",
        "linear-gradient(to left up, red, blue)", "linear-gradient(9, red, blue)",           "linear-gradient(1e39turn, red, blue)",
        "linear-gradient(red, 50%, blue)",        "linear-gradient(red 1px 2px 3px, blue)",  "my-linear-gradient(red, blue)",
        "x-repeating-linear-gradient(red, blue)", "linear-gradient(red,, blue)",             "none",
    }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expect(parse(s, black, .{}) == null);
    }
    try testing.expectEqual(64, parse("linear-gradient(90deg" ++ (comptime times(",red", 64)) ++ ")", black, .{}).?.stop_count);
    try testing.expect(parse("linear-gradient(90deg" ++ (comptime times(",red", 65)) ++ ")", black, .{}) == null);
}

test "radial gradients" {
    const parse = radial_gradient.parseRadialGradient;
    const g = parse("repeating-radial-gradient(20px 10% at right 40px, #000, #0ff 7px)", black, .{}).?;
    try testing.expect(g.repeating);
    try testing.expectEqual(radial_gradient.RadialSize{ .explicit_ellipse = .{ .rx = .{ .px = 20 }, .ry = .{ .percent = 10 } } }, g.size);
    try testing.expectEqual(radial_gradient.PositionDim{ .percent = 100 }, g.pos_x);
    try testing.expectEqual(radial_gradient.PositionDim{ .px = 40 }, g.pos_y);
    for ([_]struct { []const u8, radial_gradient.RadialShape, radial_gradient.RadialSize, [2]f32 }{
        .{ "radial-gradient(red, blue)", .ellipse, .{ .extent = .farthest_corner }, .{ 50, 50 } },
        .{ "radial-gradient(circle, red, blue)", .circle, .{ .extent = .farthest_corner }, .{ 50, 50 } },
        .{ "radial-gradient(closest-side circle at top left, red, blue)", .circle, .{ .extent = .closest_side }, .{ 0, 0 } },
        .{ "radial-gradient(5px, red, blue)", .circle, .{ .explicit_circle = .{ .px = 5 } }, .{ 50, 50 } },
        .{ "radial-gradient(at bottom, red, blue)", .ellipse, .{ .extent = .farthest_corner }, .{ 50, 100 } },
        .{ "radial-gradient(at 20%, red, blue)", .ellipse, .{ .extent = .farthest_corner }, .{ 20, 50 } },
        .{ "radial-gradient(at center left, red, blue)", .ellipse, .{ .extent = .farthest_corner }, .{ 0, 50 } },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        const got = parse(c[0], black, .{}).?;
        try testing.expectEqual(c[1], got.shape);
        try testing.expectEqual(c[2], got.size);
        try testing.expectEqual(c[3], [2]f32{ got.pos_x.percent, got.pos_y.percent });
    }
    for ([_][]const u8{
        "radial-gradient(circle 5px 6px, red, blue)", "radial-gradient(ellipse 5px, red, blue)",   "radial-gradient(-5px, red, blue)",
        "radial-gradient(at, red, blue)",             "radial-gradient(at top bottom, red, blue)", "radial-gradient(at 1px 2px 3px, red, blue)",
        "radial-gradient(circle circle, red, blue)",  "radial-gradient(5%, red, blue)",            "radial-gradient(circle, red)",
    }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expect(parse(s, black, .{}) == null);
    }
    // The first one of a list counts.
    try testing.expect(gradient.parseGradient("radial-gradient(red, blue), linear-gradient(red, blue)", black, .{}).? == .radial);
    try testing.expect(gradient.parseGradient("linear-gradient(red, blue), radial-gradient(red, blue)", black, .{}).? == .linear);
    try testing.expect(gradient.parseGradient("conic-gradient(red, blue)", black, .{}) == null);
}

test "text without sense is never a value that crashes" {
    var prng: std.Random.DefaultPrng = .init(77);
    const random = prng.random();
    const words = [_][]const u8{ "linear-gradient(", "radial-gradient(", "repeating-", "rgb(", "hsl(", ")", ",", " ", "/", "#", "1", "-", ".", "e", "9e9", "px", "%", "deg", "turn", "inset", "red", "at", "to", "top", "circle", "\n", "\xff", "0" };
    var shadows: [box_shadow.max_shadows_per_node]box_shadow.BoxShadow = undefined;
    for (0..20_000) |_| {
        var buffer: [256]u8 = undefined;
        var len: usize = 0;
        for (0..random.uintLessThan(usize, 16)) |_| {
            const word = words[random.uintLessThan(usize, words.len)];
            @memcpy(buffer[len..][0..word.len], word);
            len += word.len;
        }
        const text = buffer[0..len];
        _ = value_tokens.parseColor(text, black);
        _ = corner_radii.parseBorderRadiusShorthand(text, .{}).resolve(50, 40);
        for (shadows[0..box_shadow.parseBoxShadow(text, black, .{}, &shadows)]) |s| try testing.expect(s.isValid());
        _ = gradient.parseGradient(text, black, .{});
    }
}

test "blend modes" {
    try testing.expectEqual(.overlay, blend_mode.parseMixBlendMode(" Overlay "));
    try testing.expectEqual(.normal, blend_mode.parseMixBlendMode("hue"));
}
