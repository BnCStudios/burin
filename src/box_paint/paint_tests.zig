//! Pixels of whole boxes. Where a test says Chrome, the values were read from
//! its screenshots of the same boxes.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const box_shadow = @import("box_shadow.zig");
const gradient = @import("gradient.zig");
const value_tokens = @import("value_tokens.zig");
const pixel_ops = @import("pixel_ops.zig");
const canvas_mod = @import("canvas.zig");
const paint_box = @import("paint_box.zig");
const paint_fill = @import("paint_fill.zig");
const paint_gradient = @import("paint_gradient.zig");
const paint_border = @import("paint_border.zig");
const paint_shadow = @import("paint_shadow.zig");
const cases = @import("test_cases.zig");
const test_picture = @import("test_picture.zig");

const testing = std.testing;
const Color = geometry.Color;
const Rect = geometry.Rect;
const IntClip = geometry.IntClip;
const Canvas = canvas_mod.Canvas;
const Radii = corner_radii.ResolvedCornerRadii;
const BoxShadow = box_shadow.BoxShadow;
const Picture = test_picture.Picture;
const Rgb = test_picture.Rgb;
const black = Color.black;
const white = Color.white;

fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn color(text: []const u8) Color {
    return value_tokens.parseColor(text, black).?;
}

fn fill(p: *Picture, r: Rect, radius: f32, c: Color) void {
    paint_fill.fillBox(&p.canvas, r, .uniform(radius, r.w, r.h), c, .{});
}

/// The box of a sheet at a place, and the memory that it refers to.
const Sheet = struct {
    box: paint_box.Box,
    shadows: [box_shadow.max_shadows_per_node]BoxShadow,
    gradient: ?gradient.Gradient,

    fn init(self: *Sheet, s: cases.Sheet, x: f32, y: f32) void {
        const count = box_shadow.parseBoxShadow(s.shadow, black, .{}, &self.shadows);
        self.gradient = if (s.gradient) |g| gradient.parseGradient(g, black, .{}).? else null;
        self.box = .{
            .rect = rect(x, y, 56, 50),
            .radii = corner_radii.parseBorderRadiusShorthand(s.radius, .{}).resolve(56, 50),
            .background = if (s.background) |b| color(b) else null,
            .gradient = if (self.gradient) |*g| g else null,
            .border = .uniform(s.border),
            .border_color = color(s.color),
            .shadows = self.shadows[0..count],
        };
    }
};

test "boxes look as in Chrome, or as in the package they come from" {
    var picture: Picture = try .init(160, 120, white);
    defer picture.deinit();
    var from_chrome: usize = 0;
    var wrong = false;
    for (cases.sheets, 0..) |s, i| {
        var sheet: Sheet = undefined;
        sheet.init(s, 10, 10);
        picture.clear(white);
        try paint_box.paintBox(testing.allocator, &picture.canvas, sheet.box, .{});
        var cell: [80 * 80 * 4]u8 = undefined;
        for (0..80) |y| @memcpy(cell[y * 320 ..][0..320], picture.pixels[y * 640 ..][0..320]);
        if (cases.hash(&cell) != s.hash) {
            std.debug.print("box {d} is 0x{x:0>16}\n", .{ i, cases.hash(&cell) });
            wrong = true;
        }
        if (s.from == .chrome) from_chrome += 1;
    }
    try testing.expect(!wrong);
    try testing.expectEqual(30 + cases.fractions.len + cases.ellipses.len, from_chrome);
}

test "Chrome: rounded corners" {
    var p: Picture = try .init(320, 240, white);
    defer p.deinit();
    fill(&p, rect(20, 20, 120, 80), 16, black);
    fill(&p, rect(160, 20, 100, 100), 50, black);
    paint_fill.fillBox(&p.canvas, rect(130, 130, 150, 80), corner_radii.parseBorderRadiusShorthand("50%", .{}).resolve(150, 80), black, .{});
    const corner = [_][]const u8{
        &.{ 255, 255, 255, 255, 255, 255, 255, 255, 255, 177, 92, 49, 29, 9 },
        &.{ 255, 255, 255, 255, 255, 255, 238, 116, 12, 0, 0, 0, 0, 0 },
        &.{ 255, 255, 255, 255, 249, 141, 17, 0, 0, 0, 0, 0, 0, 0 },
        &.{ 255, 255, 255, 241, 66, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        &.{ 255, 255, 216, 39, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        &.{ 255, 235, 37, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        &.{ 250, 57, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    };
    for (corner, 20..) |row, y| try p.expectRed(22, y, row);
    // The other corners are no exact mirror images in Chrome either.
    try p.expectRed(124, 20, &.{ 10, 30, 50, 92, 178, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255 });
    try p.expectRed(124, 21, &.{ 0, 0, 0, 0, 0, 15, 116, 238, 255, 255, 255, 255, 255, 255, 255, 255 });
    try p.expectRed(124, 98, &.{ 0, 0, 0, 0, 0, 15, 119, 242, 255, 255, 255, 255, 255, 255, 255, 255 });
    try p.expectRed(124, 99, &.{ 9, 29, 49, 92, 177, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255 });
    try p.expectRed(199, 20, &.{ 255, 246, 204, 165, 125, 86, 61, 45, 32, 19, 0 });
    try p.expectRed(195, 21, &.{ 255, 245, 184, 117, 50, 2, 0 });
    try p.expectRed(188, 130, &.{ 255, 226, 192, 177, 163, 150, 137, 124, 111, 98, 85, 72, 59, 45, 32, 19, 0 });
    try p.expectRed(181, 131, &.{ 255, 252, 217, 176, 135, 94, 53, 13, 0 });
}

test "Chrome: a small rounded box is blended through a mask" {
    var p: Picture = try .init(320, 240, white);
    defer p.deinit();
    fill(&p, rect(5, 5, 25, 25), 5, black);
    fill(&p, rect(5, 50, 25, 25), 2.5, black);
    fill(&p, rect(100, 0, 60, 60), 0, color("rgb(221,34,11)"));
    fill(&p, rect(105, 5, 25, 25), 5, color("rgba(200,30,70,.5)"));
    fill(&p, rect(100, 100, 60, 60), 0, color("rgb(221,34,11)"));
    fill(&p, rect(105, 105, 25, 25), 5, color("rgb(40,110,170)"));
    for ([_]Rgb{ .{ 168, 55, 56 }, .{ 76, 94, 138 } }, 107..) |expected, x| try testing.expectEqual(expected, p.at(x, 105));
    try testing.expectEqual(Rgb{ 126, 74, 94 }, p.at(106, 106));
    try testing.expectEqual(Rgb{ 40, 109, 169 }, p.at(107, 106));
    try p.expectRed(5, 5, &.{ 255, 255, 182, 50, 16, 0 });
    try p.expectRed(5, 6, &.{ 252, 121, 1, 0 });
    try p.expectRed(5, 7, &.{ 190, 0, 0 });
    try p.expectRed(5, 8, &.{ 71, 0 });
    // A larger box would round this to full coverage.
    try p.expectRed(7, 50, &.{ 6, 0 });
    try testing.expectEqual(Rgb{ 217, 33, 19 }, p.at(107, 5));
    try testing.expectEqual(Rgb{ 212, 32, 34 }, p.at(108, 5));
    try testing.expectEqual(Rgb{ 215, 32, 26 }, p.at(106, 6));
    try testing.expectEqual(Rgb{ 210, 32, 40 }, p.at(107, 7));
}

test "Chrome: translucent fills, and opacity" {
    var p: Picture = try .init(48, 240, white);
    defer p.deinit();
    for ([_][]const u8{ "rgb(0,255,0)", "rgb(91,164,125)", "rgb(247,8,193)" }, 0..) |c, i| {
        fill(&p, rect(@floatFromInt(16 * i), 0, 16, 240), 0, color(c));
    }
    const rows = [_]struct { y: u32, rgb: u24, alpha: f32, text: []const u8, expected: [3]Rgb }{
        .{ .y = 30, .rgb = 0x4ab6df, .alpha = 0.15625, .text = "rgba(74,182,223,.15625)", .expected = .{ .{ 12, 244, 35 }, .{ 88, 167, 140 }, .{ 220, 35, 197 } } },
        .{ .y = 90, .rgb = 0xde229f, .alpha = 0.40625, .text = "rgba(222,34,159,.40625)", .expected = .{ .{ 91, 165, 65 }, .{ 145, 111, 139 }, .{ 237, 18, 179 } } },
        .{ .y = 165, .rgb = 0x97e94f, .alpha = 0.71875, .text = "rgba(151,233,79,.71875)", .expected = .{ .{ 108, 239, 57 }, .{ 133, 213, 92 }, .{ 178, 169, 112 } } },
    };
    for (rows) |row| {
        fill(&p, rect(0, @floatFromInt(row.y), 48, 15), 0, color(row.text));
        paint_fill.fillBox(&p.canvas, rect(0, @floatFromInt(row.y + 20), 48, 15), .{}, .rgb(row.rgb), .{ .opacity = row.alpha });
        for (row.expected, 0..) |expected, i| {
            try testing.expectEqual(expected, p.at(i * 16 + 8, row.y + 5));
            try testing.expectEqual(expected, p.at(i * 16 + 8, row.y + 25));
        }
    }
}

test "Chrome: blend modes" {
    const src = pixel_ops.premultiply(.{ .r = 200, .g = 90, .b = 30 }, color("rgba(0,0,0,.7)").a);
    const backdrop: pixel_ops.Rgba = .{ 91, 164, 125, 255 };
    const blended = [_]pixel_ops.Rgba{ .{ 77, 90, 48, 255 }, .{ 181, 186, 136, 255 }, .{ 127, 145, 58, 255 }, .{ 91, 112, 58, 255 }, .{ 167, 164, 125, 255 } };
    for ([_]@import("blend_mode.zig").MixBlendMode{ .multiply, .screen, .overlay, .darken, .lighten }, blended) |mode, expected| {
        errdefer std.debug.print("{t}\n", .{mode});
        try testing.expectEqual(expected, pixel_ops.blend(mode, src, backdrop, 255));
        // Nothing of the source leaves the backdrop, and the backdrop may be missing.
        try testing.expectEqual(backdrop, pixel_ops.blend(mode, src, backdrop, 0));
        try testing.expectEqual(src, pixel_ops.blend(mode, src, @splat(0), 255));
    }
}

test "Chrome: gradients are dithered" {
    const expected = [_][8]Rgb{
        .{ .{ 174, 40, 105 }, .{ 174, 42, 107 }, .{ 173, 41, 107 }, .{ 173, 43, 108 }, .{ 171, 42, 108 }, .{ 171, 43, 110 }, .{ 170, 43, 110 }, .{ 170, 44, 111 } },
        .{ .{ 175, 41, 106 }, .{ 174, 41, 106 }, .{ 174, 42, 107 }, .{ 172, 42, 108 }, .{ 172, 42, 109 }, .{ 171, 43, 109 }, .{ 170, 43, 110 }, .{ 169, 44, 111 } },
        .{ .{ 175, 41, 106 }, .{ 175, 42, 107 }, .{ 173, 41, 107 }, .{ 173, 42, 108 }, .{ 171, 42, 108 }, .{ 171, 43, 110 }, .{ 170, 43, 109 }, .{ 170, 44, 111 } },
    };
    var g = gradient.parseGradient("linear-gradient(to right,rgb(255,0,40),rgb(0,130,250))", black, .{}).?;
    // The sine of the direction may end in other bits on other systems.
    const right = g.linear.direction.angle_rad;
    for ([_]f32{ -2e-7, 0, 2e-7 }) |by| {
        g.linear.direction.angle_rad = right + by;
        var p: Picture = try .init(320, 120, white);
        defer p.deinit();
        paint_gradient.fillGradient(&p.canvas, rect(0, 60, 320, 60), .{}, &g, .{});
        for (expected, [_]usize{ 60, 61, 66 }) |row, y| for (row, 100..) |v, x| try testing.expectEqual(v, p.at(x, y));
    }
}

test "Chrome: a gradient under a round border ends where the border starts" {
    var p: Picture = try .init(160, 160, white);
    defer p.deinit();
    const g = gradient.parseGradient("linear-gradient(#fff, #eee)", black, .{}).?;
    try paint_box.paintBox(testing.allocator, &p.canvas, .{
        .rect = rect(90, 90, 56, 50),
        .radii = .uniform(6, 56, 50),
        .gradient = &g,
        .border = .uniform(1),
        .border_color = .rgb(0xcccccc),
    }, .{});
    // The left corner at the bottom.
    const chrome = [_][8]u8{
        .{ 204, 240, 240, 240, 240, 240, 240, 240 },
        .{ 208, 236, 239, 240, 239, 240, 239, 240 },
        .{ 218, 229, 239, 239, 239, 239, 239, 239 },
        .{ 237, 218, 238, 239, 239, 239, 238, 239 },
        .{ 255, 224, 220, 238, 239, 239, 239, 238 },
        .{ 255, 255, 223, 217, 228, 235, 238, 239 },
        .{ 255, 255, 255, 237, 218, 208, 204, 204 },
        .{ 255, 255, 255, 255, 255, 255, 255, 255 },
    };
    for (chrome, 133..) |row, y| {
        errdefer std.debug.print("row {d}\n", .{y});
        try p.expectRed(90, y, &row);
    }
}

test "nothing of a background shows outside of an opaque round border" {
    const g = gradient.parseGradient("linear-gradient(#000, #000)", black, .{}).?;
    for ([_]bool{ false, true }) |with_gradient| {
        var p: Picture = try .init(60, 60, white);
        defer p.deinit();
        try paint_box.paintBox(testing.allocator, &p.canvas, .{
            .rect = rect(0, 0, 56, 50),
            .radii = .uniform(12, 56, 50),
            .background = if (with_gradient) null else black,
            .gradient = if (with_gradient) &g else null,
            .border = .uniform(2),
            .border_color = .rgb(0xcccccc),
        }, .{});
        var inside: usize = 0;
        for (0..60) |y| {
            // From the left up to the first pixel that is all border.
            for (0..60) |x| {
                const shade = p.at(x, y)[0];
                if (shade == 0xcc) break;
                try testing.expect(shade > 0xcc);
            }
            if (p.at(28, y)[0] == 0) inside += 1;
        }
        try testing.expectEqual(46, inside);
    }
}

test "Chrome: boxes snap to whole pixels and thin ones keep one" {
    var p: Picture = try .init(320, 240, white);
    defer p.deinit();
    fill(&p, rect(10.5, 10.25, 100, 50), 0, black);
    fill(&p, rect(10, 80.5, 200, 0.6), 0, black);
    fill(&p, rect(230.4, 20, 1.2, 100), 0, black);
    try p.expectRed(10, 10, &.{ 255, 0 });
    try p.expectRed(109, 59, &.{ 0, 0, 255 });
    try p.expectRed(50, 60, &.{255});
    try p.expectRed(50, 9, &.{255});
    try p.expectRed(50, 80, &.{255});
    try p.expectRed(50, 81, &.{0});
    try p.expectRed(50, 82, &.{255});
    try p.expectRed(229, 50, &.{ 255, 0, 0, 255 });
}

test "without snapping the pixels at the sides are covered in part" {
    var p: Picture = try .init(20, 20, white);
    defer p.deinit();
    paint_fill.fillBox(&p.canvas, rect(4.5, 5.25, 10, 8), .{}, black, .{ .snap = false });
    const row = [_]u8{ 255, 128, 0, 0 };
    for (row, 3..) |want, x| try testing.expect(@abs(@as(i16, want) - p.at(x, 9)[0]) <= 2);
    for ([_]u8{ 255, 64, 0 }, 4..) |want, y| try testing.expect(@abs(@as(i16, want) - p.at(9, y)[0]) <= 2);
    try testing.expect(@abs(@as(i16, 255 - 64) - p.at(9, 13)[0]) <= 2);
}

test "an opaque colour with an opacity is translucent" {
    const nearly: Color = .{ .r = 255, .a = 128 };
    // A round box with a border, once by its colours and once by the opacity.
    for ([_]bool{ false, true }) |with_shadow| {
        var p: Picture = try .init(80, 70, white);
        defer p.deinit();
        var q: Picture = try .init(80, 70, white);
        defer q.deinit();
        var box: paint_box.Box = .{
            .rect = rect(10, 10, 56, 50),
            .radii = .uniform(14, 56, 50),
            .background = .rgb(0xff0000),
            .shadows = if (with_shadow) &.{.{ .offset_y = 2, .blur_radius = 6 }} else &.{},
        };
        if (!with_shadow) box.border = .uniform(8);
        try paint_box.paintBox(testing.allocator, &p.canvas, box, .{ .opacity = 128.0 / 255.0 });
        box.background = nearly;
        box.border_color.a = 128;
        box.shadows = if (with_shadow) &.{.{ .offset_y = 2, .blur_radius = 6, .color = .{ .a = 128 } }} else &.{};
        try paint_box.paintBox(testing.allocator, &q.canvas, box, .{});
        try testing.expectEqualSlices(u8, q.pixels, p.pixels);
        if (with_shadow) {
            // At the side, right inside of the box: its colour and no shadow.
            try testing.expectEqual(p.at(38, 35), p.at(10, 35));
        } else {
            // The border shows the background everywhere, also where it ends.
            try testing.expectEqual(p.at(17, 35), p.at(10, 35));
            try testing.expect(p.at(10, 35)[0] > p.at(10, 35)[1]);
        }
    }
}

test "corners are cut where they are round, and only there" {
    var p: Picture = try .init(120, 100, white);
    defer p.deinit();
    fill(&p, rect(10, 10, 80, 60), 14, .rgb(0x2563eb));
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(10, 10));
    try testing.expectEqual(Rgb{ 0x25, 0x63, 0xeb }, p.at(50, 40));
    p.clear(white);
    paint_fill.fillBox(&p.canvas, rect(0, 0, 80, 60), .{ .tl_x = 20, .tl_y = 20 }, .rgb(0x16a34a), .{});
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(1, 1));
    for ([_][2]usize{ .{ 78, 1 }, .{ 79, 0 }, .{ 1, 58 }, .{ 0, 59 }, .{ 79, 59 } }) |at| try testing.expectEqual(Rgb{ 0x16, 0xa3, 0x4a }, p.at(at[0], at[1]));
}

test "borders have the widths of their sides" {
    for ([_]f32{ 0, 12 }) |radius| {
        var p: Picture = try .init(100, 80, white);
        defer p.deinit();
        const widths: geometry.BorderWidths = .{ .top = 1, .right = 7, .bottom = 12.9, .left = 0.4 };
        try paint_border.strokeBorder(testing.allocator, &p.canvas, rect(10, 10, 80, 60), .uniform(radius, 80, 60), widths, black, .{});
        // Down through the middle: rows 10 and 58 to 69.
        for (0..80) |y| {
            errdefer std.debug.print("row {d}\n", .{y});
            try testing.expectEqual(@as(u8, if (y == 10 or (y >= 58 and y < 70)) 0 else 255), p.at(50, y)[0]);
        }
        // Across: column 10, as a thin border keeps a pixel, and 83 to 89.
        for (0..100) |x| {
            errdefer std.debug.print("column {d}\n", .{x});
            try testing.expectEqual(@as(u8, if (x == 10 or (x >= 83 and x < 90)) 0 else 255), p.at(x, 40)[0]);
        }
        try testing.expectEqual(@as(u8, if (radius == 0) 0 else 255), p.at(10, 10)[0]);
    }
}

test "a border without room inside fills the box, and none paints nothing" {
    var p: Picture = try .init(40, 40, white);
    defer p.deinit();
    var filled: Picture = try .init(40, 40, white);
    defer filled.deinit();
    const r = rect(5, 5, 30, 20);
    const radii: Radii = .uniform(6, 30, 20);
    const nan = std.math.nan(f32);
    try paint_border.strokeBorder(testing.allocator, &p.canvas, r, radii, .{ .top = nan, .left = -3 }, black, .{});
    try testing.expectEqualSlices(u8, filled.pixels, p.pixels);
    paint_fill.fillBox(&filled.canvas, r, radii, black, .{});
    try paint_border.strokeBorder(testing.allocator, &p.canvas, r, radii, .{ .top = 12, .bottom = 8 }, black, .{});
    try testing.expectEqualSlices(u8, filled.pixels, p.pixels);
}

test "outer shadows end at the box, blurred ones fade, and inset ones stay inside" {
    {
        var p: Picture = try .init(100, 100, white);
        defer p.deinit();
        try paint_box.paintBox(testing.allocator, &p.canvas, .{
            .rect = rect(20, 20, 40, 40),
            .radii = .uniform(8, 40, 40),
            .background = color("rgba(0, 128, 255, 0.5)"),
            .shadows = &.{.{ .offset_x = 10, .offset_y = 10, .spread_radius = 4, .color = color("rgba(0, 0, 0, 0.5)") }},
        }, .{});
        // Only the colour of the box, no shadow under it.
        const inside = p.at(40, 40);
        try testing.expect(inside[2] > 245 and inside[0] >= 120 and inside[0] <= 136);
        const shadow = p.at(66, 66);
        try testing.expect(shadow[0] >= 122 and shadow[0] <= 134);
        try testing.expect(shadow[0] == shadow[1] and shadow[1] == shadow[2]);
        try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(5, 5));
        // 40 + 2 * 4 pixels from 26 on.
        try testing.expectEqual(@as(u8, 255), p.at(74, 50)[0]);
        try testing.expect(p.at(73, 50)[0] < 134);
        try testing.expectEqual(@as(u8, 255), p.at(50, 74)[0]);
    }
    {
        var p: Picture = try .init(100, 100, white);
        defer p.deinit();
        try paint_box.paintBox(testing.allocator, &p.canvas, .{
            .rect = rect(20, 20, 40, 40),
            .background = white,
            .shadows = &.{.{ .offset_y = 6, .blur_radius = 12, .color = color("rgba(0, 0, 0, 0.9)") }},
        }, .{});
        const near = p.at(40, 62)[0];
        const middle = p.at(40, 68)[0];
        const far = p.at(40, 88)[0];
        try testing.expect(near < 180 and near < middle and middle < far);
        try testing.expectEqual(255, far);
        try testing.expectEqual(255, p.at(40, 40)[0]);
    }
    {
        var p: Picture = try .init(100, 100, white);
        defer p.deinit();
        try paint_box.paintBox(testing.allocator, &p.canvas, .{
            .rect = rect(10, 10, 60, 60),
            .radii = .uniform(10, 60, 60),
            .background = white,
            .shadows = &.{
                .{ .offset_x = 8, .offset_y = 8, .blur_radius = 4, .color = color("rgba(255, 0, 0, 0.8)"), .inset = true },
                .{ .offset_x = 6, .offset_y = 6, .color = .rgb(0x0000ff) },
            },
        }, .{});
        const edge = p.at(22, 14);
        try testing.expect(edge[0] > 200 and edge[1] < 180 and edge[2] < 180);
        try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(45, 45));
        try testing.expectEqual(Rgb{ 0, 0, 255 }, p.at(73, 45));
        try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(5, 40));
    }
}

test "inset shadows start at the inner side of the border, and the first one is on top" {
    var p: Picture = try .init(60, 60, white);
    defer p.deinit();
    try paint_box.paintBox(testing.allocator, &p.canvas, .{
        .rect = rect(5, 5, 50, 50),
        .border = .uniform(3),
        .border_color = .rgb(0x00ff00),
        .shadows = &.{
            .{ .spread_radius = 2, .color = .rgb(0xff0000), .inset = true },
            .{ .spread_radius = 5, .color = .rgb(0x0000ff), .inset = true },
        },
    }, .{});
    const green: Rgb = .{ 0, 255, 0 };
    const red: Rgb = .{ 255, 0, 0 };
    const blue: Rgb = .{ 0, 0, 255 };
    const none: Rgb = .{ 255, 255, 255 };
    for ([_]Rgb{ none, green, green, green, red, red, blue, blue, blue, none }, 4..) |want, x| {
        errdefer std.debug.print("column {d}\n", .{x});
        try testing.expectEqual(want, p.at(x, 30));
        try testing.expectEqual(want, p.at(30, x));
        try testing.expectEqual(want, p.at(59 - x, 30));
    }
    // A spread that leaves nothing open fills the inside.
    p.clear(white);
    try paint_shadow.paintInsetShadow(testing.allocator, &p.canvas, rect(5, 5, 50, 50), .{}, .uniform(3), .{ .spread_radius = 25, .color = black }, .{});
    try testing.expectEqual(0, p.at(30, 30)[0]);
    try testing.expectEqual(0, p.at(8, 8)[0]);
    try testing.expectEqual(255, p.at(7, 30)[0]);
}

/// A box with everything, larger than the others.
const Everything = struct {
    shadows: [4]BoxShadow = .{
        .{ .offset_x = 2, .offset_y = -3, .blur_radius = 5, .color = .{ .r = 200, .g = 20, .b = 20, .a = 180 }, .inset = true },
        .{ .offset_x = 4, .offset_y = 5, .blur_radius = 7, .spread_radius = 2, .color = .{ .a = 120 } },
        .{ .offset_x = -1, .spread_radius = 1, .color = .{ .b = 90, .a = 200 }, .inset = true },
        .{ .offset_y = -4, .blur_radius = 1, .spread_radius = -2, .color = .rgb(0x336699) },
    },
    gradient: gradient.Gradient,

    fn init() Everything {
        return .{ .gradient = gradient.parseGradient("radial-gradient(circle at 30% 20%, rgba(255,0,0,.5), #0c0 60%, rgba(0,0,255,.2))", black, .{}).? };
    }

    fn box(self: *const Everything, r: Rect) paint_box.Box {
        return .{
            .rect = r,
            .radii = .{ .tl_x = 20, .tl_y = 12, .tr_x = 5, .tr_y = 5, .br_x = 30, .br_y = 30, .bl_x = 9, .bl_y = 26 },
            .background = .{ .r = 250, .g = 240, .b = 220, .a = 210 },
            .gradient = &self.gradient,
            .border = .{ .top = 2, .right = 5, .bottom = 1, .left = 3 },
            .border_color = .{ .r = 10, .g = 60, .b = 90, .a = 200 },
            .shadows = &self.shadows,
        };
    }
};

test "painting in tiles equals painting at once" {
    var whole: Picture = try .init(110, 96, white);
    defer whole.deinit();
    var tiled: Picture = try .init(110, 96, white);
    defer tiled.deinit();
    const everything: Everything = .init();
    for (0..cases.sheets.len + 3) |i| {
        var sheet: Sheet = undefined;
        const box = if (i < cases.sheets.len) blk: {
            // Some of the box is outside of the picture.
            sheet.init(cases.sheets[i], if (i % 2 == 0) 12 else -9, if (i % 3 == 0) 60 else -7);
            break :blk sheet.box;
        } else everything.box(switch (i - cases.sheets.len) {
            0 => rect(8, 6, 90, 80),
            1 => rect(-20, -31, 150, 90),
            else => rect(33.4, 40.7, 200, 100),
        });
        const opacity: f32 = if (i % 5 == 4) 0.6 else 1;
        errdefer std.debug.print("box {d}\n", .{i});
        whole.clear(.rgb(0xe0f0ff));
        try paint_box.paintBox(testing.allocator, &whole.canvas, box, .{ .opacity = opacity });
        for ([_][2]i32{ .{ 13, 17 }, .{ 110, 5 }, .{ 37, 96 } }) |size| {
            tiled.clear(.rgb(0xe0f0ff));
            var y: i32 = 0;
            while (y < 96) : (y += size[1]) {
                var x: i32 = 0;
                while (x < 110) : (x += size[0]) {
                    const tile = tiled.canvas.clipped(.{ .x0 = x, .y0 = y, .x1 = x + size[0], .y1 = y + size[1] });
                    try paint_box.paintBox(testing.allocator, &tile, box, .{ .opacity = opacity });
                }
            }
            try testing.expectEqualSlices(u8, whole.pixels, tiled.pixels);
        }
    }
}

test "a box that is partly above the canvas looks as below it" {
    var all: Picture = try .init(80, 160, white);
    defer all.deinit();
    var cut: Picture = try .init(80, 100, white);
    defer cut.deinit();
    // Gradients are dithered by the place of the pixel.
    for (cases.sheets[0..36], 0..) |s, i| {
        for ([_]f32{ 1, 8, 20, 45 }) |up| {
            var sheet: Sheet = undefined;
            sheet.init(s, 10, 60 - up);
            all.clear(white);
            try paint_box.paintBox(testing.allocator, &all.canvas, sheet.box, .{});
            sheet.init(s, 10, -up);
            cut.clear(white);
            try paint_box.paintBox(testing.allocator, &cut.canvas, sheet.box, .{});
            const inset = sheet.box.shadows.len > 0 and sheet.box.shadows[0].inset;
            for (all.pixels[60 * 320 ..], cut.pixels, 0..) |want, got, at| {
                errdefer std.debug.print("box {d}, {d} up: {d},{d} is {d} instead of {d}\n", .{ i, up, at / 4 % 80, at / 320, got, want });
                // The mask of an inset shadow starts at the canvas, which moves its rows between the
                // pixel rows, and lines of one pixel round differently above zero and below.
                try testing.expect(@abs(@as(i16, want) - got) <= @as(u16, if (inset) 9 else if (s.border == 1) 9 else 0));
            }
        }
    }
}

test "rows may have pixels between them, and nothing else is written" {
    const width = 100;
    const height = 90;
    const stride = 113;
    const everything: Everything = .init();
    var plain: Picture = try .init(width, height, .rgb(0x123456));
    defer plain.deinit();
    const memory = try testing.allocator.alloc(u8, (stride * (height - 1) + width + 7) * 4);
    defer testing.allocator.free(memory);
    @memset(memory, 0xaa);
    const canvas: Canvas = try .initStride(memory[12..], width, height, stride);
    for (0..height) |y| @memcpy(memory[12 + y * stride * 4 ..][0 .. width * 4], plain.pixels[y * width * 4 ..][0 .. width * 4]);
    for ([_]Rect{ rect(5, 5, 90, 80), rect(-40, -30, 400, 300) }) |r| {
        try paint_box.paintBox(testing.allocator, &plain.canvas, everything.box(r), .{});
        try paint_box.paintBox(testing.allocator, &canvas, everything.box(r), .{});
    }
    for (memory, 0..) |v, i| {
        const at = std.math.sub(usize, i, 12) catch {
            try testing.expectEqual(0xaa, v);
            continue;
        };
        const x = at / 4 % stride;
        const y = at / 4 / stride;
        const want = if (x < width and y < height) plain.pixels[(y * width + x) * 4 + at % 4] else 0xaa;
        try testing.expectEqual(want, v);
    }
}

test "premultiplied canvases hold the same picture" {
    const everything: Everything = .init();
    for ([_]Color{ white, .{ .r = 90, .g = 200, .b = 30, .a = 128 }, .transparent }) |background| {
        var straight: Picture = try .init(100, 90, background);
        defer straight.deinit();
        const under = pixel_ops.premultiply(background, background.a);
        var premultiplied: Picture = try .init(100, 90, .{ .r = under[0], .g = under[1], .b = under[2], .a = under[3] });
        defer premultiplied.deinit();
        premultiplied.canvas.alpha = .premultiplied;
        try paint_box.paintBox(testing.allocator, &straight.canvas, everything.box(rect(8, 6, 80, 70)), .{});
        try paint_box.paintBox(testing.allocator, &premultiplied.canvas, everything.box(rect(8, 6, 80, 70)), .{});
        if (background.a == 255) try testing.expectEqualSlices(u8, straight.pixels, premultiplied.pixels);
        for (0..100 * 90) |i| {
            const a = straight.pixels[i * 4 ..][0..4].*;
            const b = premultiplied.pixels[i * 4 ..][0..4].*;
            const want: [4]u8 = pixel_ops.premultiply(.{ .r = a[0], .g = a[1], .b = a[2] }, a[3]);
            errdefer std.debug.print("{d},{d}: {any} and {any}\n", .{ i % 100, i / 100, want, b });
            // Each part of the box rounds the straight pixel once more.
            for (0..4) |c| try testing.expect(@abs(@as(i16, want[c]) - b[c]) <= 3);
            for (b[0..3]) |v| try testing.expect(v <= b[3]);
        }
    }
}

test "transparent paint leaves every pixel alone" {
    var p: Picture = try .init(100, 60, .{ .r = 100, .g = 0, .b = 0, .a = 1 });
    defer p.deinit();
    var before: [100 * 60 * 4]u8 = undefined;
    @memcpy(&before, p.pixels);
    const g = gradient.parseGradient("linear-gradient(transparent, transparent)", black, .{}).?;
    const shadows = [_]BoxShadow{ .{ .blur_radius = 9, .color = .transparent }, .{ .blur_radius = 9, .color = .transparent, .inset = true } };
    for ([_]f32{ 0, 8 }) |radius| try paint_box.paintBox(testing.allocator, &p.canvas, .{
        .rect = rect(5, 5, 60, 40),
        .radii = .uniform(radius, 60, 40),
        .background = .transparent,
        .gradient = &g,
        .border = .uniform(4),
        .border_color = .transparent,
        .shadows = &shadows,
    }, .{});
    const everything: Everything = .init();
    try paint_box.paintBox(testing.allocator, &p.canvas, everything.box(rect(5, 5, 60, 40)), .{ .opacity = 0 });
    // Outside of the canvas, also.
    try paint_box.paintBox(testing.allocator, &p.canvas, everything.box(rect(500, -900, 60, 40)), .{});
    try testing.expectEqualSlices(u8, &before, p.pixels);
}

test "boxes that are larger than any number of pixels" {
    var p: Picture = try .init(320, 240, white);
    defer p.deinit();
    fill(&p, rect(-1e30, 5, 1e30, 20), 9, black);
    fill(&p, rect(-9000, 30, 20000, 20), 9, black);
    fill(&p, rect(200, 200, 1, 1), 9e9, black);
    paint_fill.fillBox(&p.canvas, rect(60, 200, 2, 30), corner_radii.parseBorderRadiusShorthand(".01px 1px 9px 0", .{}).resolve(2, 30), black, .{});
    try p.expectRed(50, 40, &.{ 0, 0, 0 });
    try p.expectRed(5, 100, &.{ 255, 255, 255 });
    try p.expectRed(60, 215, &.{ 0, 0, 255 });

    const gpa = testing.allocator;
    const c = &p.canvas;
    const five: BoxShadow = .{ .blur_radius = 5 };
    const far: BoxShadow = .{ .blur_radius = 5, .spread_radius = 3e9 };
    const long = rect(8, 8, 1e10, 50);
    const wide = rect(8, 8, 3e9, 3e9);
    const box = rect(8, 8, 800, 800);
    const large = rect(8, 8, 4000, 4000);
    try paint_shadow.paintOuterShadow(gpa, c, long, .uniform(3e9, long.w, long.h), five, false, .{});
    try paint_border.strokeBorder(gpa, c, long, .uniform(3e9, long.w, long.h), .uniform(2), .rgb(0xff0000), .{});
    try paint_shadow.paintOuterShadow(gpa, c, wide, .uniform(1.5e9, wide.w, wide.h), five, false, .{});
    try paint_shadow.paintInsetShadow(gpa, c, wide, .uniform(1.5e9, wide.w, wide.h), .uniform(1), five, .{});
    try paint_border.strokeBorder(gpa, c, wide, .uniform(1.5e9, wide.w, wide.h), .uniform(1), .rgb(0xff0000), .{});
    try paint_shadow.paintOuterShadow(gpa, c, box, .uniform(400, 800, 800), far, false, .{});
    try paint_shadow.paintInsetShadow(gpa, c, box, .uniform(400, 800, 800), .{}, far, .{});
    try paint_border.strokeBorder(gpa, c, large, .uniform(2000, 4000, 4000), .uniform(3), .rgb(0xff0000), .{});
    try paint_shadow.paintOuterShadow(gpa, c, large, .uniform(2000, 4000, 4000), far, false, .{});
}

test "numbers without sense never crash, and paint nothing if the box has none" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const wild = [_]f32{ nan, inf, -inf, std.math.floatMax(f32), -std.math.floatMax(f32), 1e30, 3e9, 1e6, 70000.5, 8001, -5000, -1, -0.3, 0, 1e-30, 0.49, 1, 2.5, 30, 77 };
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    const Pick = struct {
        r: std.Random,

        fn one(self: @This(), usual: f32) f32 {
            return if (self.r.uintLessThan(u8, 3) == 0) wild[self.r.uintLessThan(usize, wild.len)] else usual;
        }
    };
    const pick: Pick = .{ .r = random };
    var p: Picture = try .init(40, 30, white);
    defer p.deinit();
    var everything: Everything = .init();
    for (0..4000) |i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const r = rect(pick.one(4), pick.one(3), pick.one(30), pick.one(22));
        for (&everything.shadows) |*s| {
            s.offset_x = pick.one(1);
            s.offset_y = pick.one(-2);
            s.blur_radius = pick.one(3);
            s.spread_radius = pick.one(1);
        }
        var box = everything.box(r);
        inline for (@typeInfo(Radii).@"struct".field_names) |name| @field(box.radii, name) = pick.one(6);
        inline for (@typeInfo(geometry.BorderWidths).@"struct".field_names) |name| @field(box.border, name) = pick.one(2);
        if (!r.isFinite() or r.isEmpty()) p.clear(white);
        try paint_box.paintBox(testing.allocator, &p.canvas, box, .{ .opacity = pick.one(1), .snap = random.boolean() });
        if (!r.isFinite() or r.isEmpty()) for (p.pixels) |v| try testing.expectEqual(255, v);
    }
}

test "a corner that is round in one direction only is sharp" {
    // Less than the distance from 10 to the next number, so that the corner has no width or no height.
    const least = 1e-7;
    var p: Picture = try .init(40, 40, white);
    defer p.deinit();
    for ([_][2]f32{ .{ least, 20 }, .{ 20, least }, .{ least, 7 }, .{ 7, least }, .{ least, least } }) |r| for (0..4) |corner| for ([_]bool{ false, true }) |snap| {
        errdefer std.debug.print("{any} at corner {d}\n", .{ r, corner });
        const radii: Radii = switch (corner) {
            0 => .{ .tl_x = r[0], .tl_y = r[1] },
            1 => .{ .tr_x = r[0], .tr_y = r[1] },
            2 => .{ .br_x = r[0], .br_y = r[1] },
            else => .{ .bl_x = r[0], .bl_y = r[1] },
        };
        p.clear(white);
        paint_fill.fillBox(&p.canvas, rect(10, 10, 20, 20), radii, black, .{ .snap = snap });
        for (0..40) |y| for (0..40) |x| {
            const in = x >= 10 and x < 30 and y >= 10 and y < 30;
            errdefer std.debug.print("{d},{d}\n", .{ x, y });
            try testing.expectEqual(@as(u8, if (in) 0 else 255), p.at(x, y)[0]);
        };
    };
}

test "two round corners across a large box leave only what is in both" {
    var p: Picture = try .init(20, 20, white);
    defer p.deinit();
    const radii: Radii = .{ .tl_x = 4000, .tl_y = 4000, .br_x = 4000, .br_y = 4000 };
    paint_fill.fillBox(&p.canvas, rect(-3990, -3990, 4000, 4000), radii, black, .{});
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(0, 0));
    // The corner at the bottom ends 4000 pixels from -2820,-2820, which is at 8.4,8.4.
    p.clear(white);
    paint_fill.fillBox(&p.canvas, rect(-2820, -2820, 4000, 4000), radii, black, .{});
    for (0..20) |i| {
        errdefer std.debug.print("{d}\n", .{i});
        if (i != 8) try testing.expectEqual(@as(u8, if (i < 8) 0 else 255), p.at(i, i)[0]);
    }
}

test "a border of a box that is almost nothing paints nothing" {
    var p: Picture = try .init(3, 3, white);
    defer p.deinit();
    for ([_]f32{ 0, 1.5 }) |at| for ([_]f32{ 0, 0.0002 }) |radius| {
        const r = rect(at, at, 0.0005, 0.0005);
        try paint_border.strokeBorder(testing.allocator, &p.canvas, r, .uniform(radius, r.w, r.h), .uniform(0.0001), black, .{ .snap = false });
    };
    for (p.pixels) |v| try testing.expectEqual(255, v);
}

test "the shadow of a sharp box that starts far away" {
    var p: Picture = try .init(1, 1, white);
    defer p.deinit();
    const shadow: BoxShadow = .{ .blur_radius = 0.25 };
    // The box hides its own shadow.
    try paint_shadow.paintOuterShadow(testing.allocator, &p.canvas, rect(-8388609, 0, 8388610, 10), .{}, shadow, false, .{ .snap = false });
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p.at(0, 0));
    var below = shadow;
    below.offset_y = 10;
    try paint_shadow.paintOuterShadow(testing.allocator, &p.canvas, rect(-8388609, -10, 8388610, 10), .{}, below, false, .{ .snap = false });
    try testing.expectEqual(Rgb{ 0, 0, 0 }, p.at(0, 0));
}

/// Paints a white box whose shadow is written as in CSS.
fn paintShadowOf(p: *Picture, r: Rect, radius: f32, text: []const u8, snap: bool) !void {
    var shadows: [box_shadow.max_shadows_per_node]BoxShadow = undefined;
    const count = box_shadow.parseBoxShadow(text, black, .{}, &shadows);
    try testing.expectEqual(1, count);
    try paint_box.paintBox(testing.allocator, &p.canvas, .{
        .rect = r,
        .radii = .uniform(radius, r.w, r.h),
        .background = white,
        .shadows = shadows[0..count],
    }, .{ .snap = snap });
}

test "a wide spread darkens all around the box, and a far offset moves the shadow all the way" {
    {
        var p: Picture = try .init(900, 40, white);
        defer p.deinit();
        for ([_][]const u8{ "0 0 0 9999px rgba(0,0,0,.5)", "0 0 0 1e30px rgba(0,0,0,.5)", "0 0 0 3.4e38px rgba(0,0,0,.5)", "0 0 4px 9999px rgba(0,0,0,.5)" }) |text| {
            for ([_]f32{ 0, 6 }) |radius| {
                errdefer std.debug.print("{s}, radius {d}\n", .{ text, radius });
                p.clear(white);
                try paintShadowOf(&p, rect(440, 10, 20, 20), radius, text, true);
                try testing.expectEqual(255, p.at(450, 20)[0]);
                for (0..40) |y| for (0..900) |x| {
                    if (x >= 440 and x < 460 and y >= 10 and y < 30) continue;
                    errdefer std.debug.print("{d},{d}\n", .{ x, y });
                    // 255 * (1 - 128 / 255), whichever way it is rounded.
                    try testing.expect(@abs(@as(i16, 127) - p.at(x, y)[0]) <= 1);
                };
            }
        }
    }
    {
        var p: Picture = try .init(2600, 20, white);
        defer p.deinit();
        try paintShadowOf(&p, rect(10, 5, 10, 10), 0, "2500px 0 #000", true);
        for (0..2600) |x| {
            errdefer std.debug.print("{d}\n", .{x});
            try testing.expectEqual(@as(u8, if (x >= 2510 and x < 2520) 0 else 255), p.at(x, 10)[0]);
        }
    }
    var p: Picture = try .init(40, 30, white);
    defer p.deinit();
    // Out of sight, or smaller than nothing.
    for ([_][]const u8{ "9999px 0 #000", "0 -1e9px 3px #000", "3.4e38px 0 #000", "0 0 0 -9999px #000", "0 0 3px -3.4e38px #000", "inset 0 0 0 -9999px #000", "inset 0 0 0 -3.4e38px #000" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try paintShadowOf(&p, rect(5, 5, 30, 20), 4, text, true);
        for (p.pixels) |v| try testing.expectEqual(255, v);
    }
    // What casts these has no hole in sight.
    for ([_][]const u8{ "inset 9999px 0 #000", "inset 0 -1e9px #000", "inset -3.4e38px -20000001px #000", "inset 1e30px 0 3px #000", "inset 0 0 0 9999px #000", "inset 0 0 0 3.4e38px #000" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        p.clear(white);
        try paintShadowOf(&p, rect(5, 5, 30, 20), 0, text, true);
        for (0..30) |y| for (0..40) |x| {
            const in = x >= 5 and x < 35 and y >= 5 and y < 25;
            try testing.expectEqual(@as(u8, if (in) 0 else 255), p.at(x, y)[0]);
        };
    }
}

test "a blur of 256 pixels has twice the deviation of one of 128" {
    var p: Picture = try .init(300, 1, white);
    defer p.deinit();
    // One deviation from a straight side a normal distribution has 15.9%.
    for ([_]struct { []const u8, usize }{ .{ "0 0 256px #000", 128 }, .{ "0 0 128px #000", 64 }, .{ "0 0 999px #000", 128 } }) |c| {
        errdefer std.debug.print("{s}: {d}\n", .{ c[0], p.at(c[1], 0)[0] });
        p.clear(white);
        try paintShadowOf(&p, rect(-3000, -1500, 3000, 3000), 0, c[0], true);
        try testing.expect(@abs(255.0 * (1.0 - 0.159) - @as(f32, @floatFromInt(p.at(c[1], 0)[0]))) <= 4);
    }
}

test "shadows with any finite lengths can be painted" {
    const lengths = [_][]const u8{ "0px", "9999px", "-9999px", "8388609px", "-8388609px", "2e9px", "-2e9px", "3.4e38px", "-3.4e38px" };
    var p: Picture = try .init(24, 16, white);
    defer p.deinit();
    for (lengths) |x| for (lengths) |y| for (lengths) |spread| for ([_][]const u8{ "0px", "0.25px", "3px" }) |blur| for ([_][]const u8{ "", " inset" }) |inset| {
        var buffer: [96]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "{s} {s} {s} {s} red{s}", .{ x, y, blur, spread, inset });
        errdefer std.debug.print("{s}\n", .{text});
        try paintShadowOf(&p, rect(4, 3, 15, 9), 0, text, true);
        try paintShadowOf(&p, rect(4.3, 2.6, 15, 9), 3, text, false);
    };
    for ([_][]const u8{ "1e9px", "-9999px" }) |far| for ([_][]const u8{ "", " inset" }) |inset| {
        var buffer: [96]u8 = undefined;
        try paintShadowOf(&p, rect(4, 3, 15, 9), 3, try std.fmt.bufPrint(&buffer, "{s} 0 1e30px 1e9px{s}", .{ far, inset }), true);
    };
}

fn paintEverything(allocator: std.mem.Allocator, canvas: *const Canvas) !void {
    const everything: Everything = .init();
    var box = everything.box(rect(8, 6, 80, 70));
    try paint_box.paintBox(allocator, canvas, box, .{});
    // A sharp box, an even border, and one of a single pixel take other ways.
    box.radii = .{};
    try paint_box.paintBox(allocator, canvas, box, .{});
    box.radii = .uniform(12, 80, 70);
    for ([_]f32{ 1, 4 }) |width| {
        box.border = .uniform(width);
        try paint_box.paintBox(allocator, canvas, box, .{});
    }
}

test "running out of memory frees every mask" {
    var p: Picture = try .init(100, 90, white);
    defer p.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, paintEverything, .{&p.canvas});
}
