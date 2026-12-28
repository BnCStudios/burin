//! Colour stops, directions and sizes of gradients.

const std = @import("std");
const geometry = @import("geometry.zig");
const gradient = @import("gradient.zig");
const gradient_stops = @import("gradient_stops.zig");
const linear_gradient = @import("linear_gradient.zig");
const radial_gradient = @import("radial_gradient.zig");
const paint_gradient = @import("paint_gradient.zig");
const Picture = @import("test_picture.zig").Picture;

const testing = std.testing;
const Stop = gradient_stops.ColorStop;
const Position = gradient_stops.StopPosition;
const Direction = linear_gradient.Direction;
const LinearGradient = linear_gradient.LinearGradient;
const RadialGradient = radial_gradient.RadialGradient;
const black = geometry.Color.black;
const white = geometry.Color.white;
const inf = std.math.inf(f32);
const nan = std.math.nan(f32);
const huge = std.math.floatMax(f32);

fn expectStops(positions: []const Position, line: f32, expected: []const f32) !void {
    var stops: [gradient_stops.max_stops]Stop = undefined;
    for (positions, stops[0..positions.len], 0..) |pos, *stop, i| stop.* = .{ .color = .{ .r = @intCast(i) }, .pos = pos };
    var out: [gradient_stops.max_stops]gradient_stops.ResolvedStop = undefined;
    try testing.expectEqual(positions.len, gradient_stops.resolve(stops[0..positions.len], line, &out));
    for (out[0..positions.len], expected, 0..) |stop, t, i| {
        errdefer std.debug.print("stop {d} at {d} instead of {d}\n", .{ i, stop.t, t });
        try testing.expectApproxEqAbs(t, stop.t, 1e-5);
        try testing.expectEqual(i, stop.color.r);
    }
}

test "missing and unordered stops are fixed as CSS has it" {
    try expectStops(&.{ .auto, .auto }, 50, &.{ 0, 1 });
    try expectStops(&.{ .{ .percent = 30 }, .{ .percent = 10 }, .auto }, 100, &.{ 0.3, 0.3, 1 });
    try expectStops(&.{ .auto, .auto, .auto, .{ .px = 60 }, .auto, .auto }, 80, &.{ 0, 0.25, 0.5, 0.75, 0.875, 1 });
    // A missing stop goes between its neighbours after they are in order.
    try expectStops(&.{ .{ .percent = 80 }, .auto, .{ .percent = 20 }, .{ .percent = 90 } }, 1, &.{ 0.8, 0.8, 0.8, 0.9 });
    // The last one may be beyond 100%, and the ones before that count.
    try expectStops(&.{ .auto, .{ .percent = 150 }, .auto }, 1, &.{ 0, 1.5, 1.5 });
    try expectStops(&.{ .{ .percent = -50 }, .auto, .auto }, 1, &.{ -0.5, 0.25, 1 });
    // Lengths on a line without a length.
    try expectStops(&.{ .{ .px = 5 }, .{ .px = 9 } }, 0, &.{ 0, 0 });
}

test "stops without sense count as missing" {
    try expectStops(&.{ .{ .percent = nan }, .{ .px = inf }, .{ .percent = -inf } }, 10, &.{ 0, 0.5, 1 });
    try expectStops(&.{ .{ .px = 5 }, .{ .px = nan }, .{ .px = 10 } }, 10, &.{ 0.5, 0.75, 1 });
    // Huge positions stay finite, also between two of them.
    try expectStops(&.{ .{ .px = -huge }, .auto, .{ .px = huge } }, 1e-3, &.{ -1e30, 0, 1e30 });
}

test "a gradient has two to 64 stops" {
    const stops: [65]Stop = @splat(.{ .color = black });
    try testing.expectError(error.TooFewStops, LinearGradient.init(.{ .angle_rad = 0 }, stops[0..1]));
    try testing.expectError(error.TooManyStops, RadialGradient.init(.circle, .{ .extent = .closest_side }, &stops));
    try testing.expectEqual(64, (try LinearGradient.init(.{ .angle_rad = 0 }, stops[0..64])).stop_count);
}

test "the line of a gradient" {
    const pi = std.math.pi;
    for ([_]struct { f32, [3]f32 }{
        .{ 0, .{ 0, -1, 60 } },
        .{ pi / 2.0, .{ 1, 0, 100 } },
        .{ pi, .{ 0, 1, 60 } },
        .{ pi * 1.5, .{ -1, 0, 100 } },
        // A clock's hand at half past one.
        .{ pi / 4.0, .{ @sqrt(0.5), -@sqrt(0.5), 160 * @sqrt(0.5) } },
        .{ pi / 6.0, .{ 0.5, -@sqrt(0.75), 50 + 60 * @sqrt(0.75) } },
    }) |c| {
        const axis = (Direction{ .angle_rad = c[0] }).resolveAxis(100, 60);
        errdefer std.debug.print("{d}: {any}\n", .{ c[0], axis });
        try testing.expectApproxEqAbs(c[1][0], axis.dx, 1e-5);
        try testing.expectApproxEqAbs(c[1][1], axis.dy, 1e-5);
        try testing.expectApproxEqAbs(c[1][2], axis.length, 1e-3);
    }
    // To a corner: it has 100%, and the two beside it have 50%.
    for ([_]struct { Direction.Corner, [2]f32 }{
        .{ .top_right, .{ 50, -30 } },
        .{ .bottom_right, .{ 50, 30 } },
        .{ .bottom_left, .{ -50, 30 } },
        .{ .top_left, .{ -50, -30 } },
    }) |c| {
        const axis = (Direction{ .to_corner = c[0] }).resolveAxis(100, 60);
        const x, const y = c[1];
        try testing.expectApproxEqAbs(axis.length / 2, axis.dx * x + axis.dy * y, 1e-3);
        try testing.expectApproxEqAbs(0, axis.dx * x - axis.dy * y, 1e-3);
        try testing.expectApproxEqAbs(1, std.math.hypot(axis.dx, axis.dy), 1e-5);
    }
}

test "the size of a radial gradient" {
    const stops = [_]Stop{ .{ .color = black }, .{ .color = white } };
    const Case = struct { radial_gradient.RadialShape, radial_gradient.RadialSize, [2]f32 };
    // Around (30, 20) in a box of 100 by 60.
    for ([_]Case{
        .{ .circle, .{ .extent = .closest_side }, .{ 20, 20 } },
        .{ .circle, .{ .extent = .farthest_side }, .{ 70, 70 } },
        .{ .circle, .{ .extent = .closest_corner }, .{ @sqrt(1300.0), @sqrt(1300.0) } },
        .{ .circle, .{ .extent = .farthest_corner }, .{ @sqrt(6500.0), @sqrt(6500.0) } },
        .{ .ellipse, .{ .extent = .closest_side }, .{ 30, 20 } },
        .{ .ellipse, .{ .extent = .farthest_side }, .{ 70, 40 } },
        // As round as the ones for the sides, but through the corner.
        .{ .ellipse, .{ .extent = .closest_corner }, .{ 30 * @sqrt(2.0), 20 * @sqrt(2.0) } },
        .{ .ellipse, .{ .extent = .farthest_corner }, .{ 70 * @sqrt(2.0), 40 * @sqrt(2.0) } },
        .{ .circle, .{ .explicit_circle = .{ .px = 7 } }, .{ 7, 7 } },
        .{ .ellipse, .{ .explicit_ellipse = .{ .rx = .{ .percent = 25 }, .ry = .{ .percent = 25 } } }, .{ 25, 15 } },
        .{ .circle, .{ .explicit_circle = .{ .px = -7 } }, .{ 0, 0 } },
        .{ .ellipse, .{ .explicit_ellipse = .{ .rx = .{ .px = nan }, .ry = .{ .px = inf } } }, .{ 0, 0 } },
    }) |c| {
        var g: RadialGradient = try .init(c[0], c[1], &stops);
        g.pos_x = .{ .px = 30 };
        g.pos_y = .{ .percent = 100.0 / 3.0 };
        const geom = g.resolveGeometry(100, 60);
        errdefer std.debug.print("{any}: {any}\n", .{ c, geom });
        try testing.expectApproxEqAbs(30, geom.cx, 1e-3);
        try testing.expectApproxEqAbs(20, geom.cy, 1e-3);
        try testing.expectApproxEqAbs(c[2][0], geom.rx, 1e-3);
        try testing.expectApproxEqAbs(c[2][1], geom.ry, 1e-3);
    }
}

fn painted(width: u32, height: u32, text: []const u8, background: geometry.Color) !Picture {
    var picture: Picture = try .init(width, height, background);
    const g = gradient.parseGradient(text, black, .{}).?;
    paint_gradient.fillGradient(&picture.canvas, .{ .w = @floatFromInt(width), .h = @floatFromInt(height) }, .{}, &g, .{});
    return picture;
}

test "linear gradients run where they say" {
    {
        var p = try painted(80, 40, "linear-gradient(90deg, #ff0000, #0000ff)", white);
        defer p.deinit();
        const left = p.at(4, 20);
        const right = p.at(75, 20);
        try testing.expect(left[0] > 200 and left[2] < 60);
        try testing.expect(right[2] > 200 and right[0] < 60);
    }
    // The first colour is where the line starts.
    for ([_]struct { []const u8, [2]usize, [2]usize }{
        .{ "linear-gradient(0deg, red, blue)", .{ 20, 38 }, .{ 20, 1 } },
        .{ "linear-gradient(red, blue)", .{ 20, 1 }, .{ 20, 38 } },
        .{ "linear-gradient(to left, red, blue)", .{ 38, 20 }, .{ 1, 20 } },
        .{ "linear-gradient(45deg, red, blue)", .{ 1, 38 }, .{ 38, 1 } },
        .{ "linear-gradient(135deg, red, blue)", .{ 1, 1 }, .{ 38, 38 } },
        .{ "linear-gradient(to top left, red, blue)", .{ 38, 38 }, .{ 1, 1 } },
        .{ "linear-gradient(to bottom left, red, blue)", .{ 38, 1 }, .{ 1, 38 } },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        var p = try painted(40, 40, c[0], white);
        defer p.deinit();
        const from = p.at(c[1][0], c[1][1]);
        const to = p.at(c[2][0], c[2][1]);
        try testing.expect(from[0] > 235 and from[2] < 20);
        try testing.expect(to[2] > 235 and to[0] < 20);
    }
}

test "gradients along the sides do not tilt" {
    // The middle of the only row or column is at the hard stop. Chrome 150
    // paints all of these blue.
    for ([_][]const u8{ "red 50%, blue 50%", "0deg, red 50%, blue 50%", "-180deg, red 50%, blue 50%", "900deg, red 50%, blue 50%" }) |stops| {
        try expectAllBlue(100, 1, stops);
    }
    for ([_][]const u8{ "90deg, red 50%, blue 50%", "270deg, red 50%, blue 50%", "to left, red 50%, blue 50%", "-90deg, red 50%, blue 50%" }) |stops| {
        try expectAllBlue(1, 100, stops);
    }
    try testing.expectEqual(0, (Direction{ .angle_rad = std.math.pi }).resolveAxis(100, 1).dx);
    // Near a side is not along it.
    for ([_]f32{ 0.000001, -0.000001, std.math.pi - 0.001, std.math.pi / 2.0 + 0.000002, 16777216 }) |angle| {
        const axis = (Direction{ .angle_rad = angle }).resolveAxis(100, 1);
        try testing.expect(axis.dx != 0 and axis.dy != 0);
        try testing.expectApproxEqAbs(@sin(@as(f64, angle)), axis.dx, 1e-6);
        try testing.expectApproxEqAbs(-@cos(@as(f64, angle)), axis.dy, 1e-6);
    }
    // Every whole quarter, in each unit, however many turns. The next f32 is none.
    for ([_]f32{ 0, 40, -40, 1024, 4096, -65536 }) |more| for (0..4) |i| {
        const quarter = more + @as(f32, @floatFromInt(i));
        for ([_]struct { f32, []const u8 }{ .{ 90, "deg" }, .{ 100, "grad" }, .{ 0.25, "turn" } }) |unit| {
            const whole = quarter * unit[0];
            const axis = try parsedAxis(whole, unit[1]);
            try testing.expectEqual(([4]f32{ 0, 1, 0, -1 })[i], axis[0]);
            try testing.expectEqual(([4]f32{ -1, 0, 1, 0 })[i], axis[1]);
            if (whole == 0) continue;
            for ([_]f32{ inf, -inf }) |towards| {
                const near = try parsedAxis(std.math.nextAfter(f32, whole, towards), unit[1]);
                try testing.expect(near[0] != 0 and near[1] != 0);
            }
        }
    };
    // No number of radians is a quarter exactly, and the nearest one counts.
    for ([_]struct { f32, [2]f32 }{ .{ 6.2831855, .{ 0, -1 } }, .{ 12.566371, .{ 0, -1 } }, .{ -12.566371, .{ 0, -1 } }, .{ 14.137167, .{ 1, 0 } }, .{ 31.415926, .{ 0, -1 } }, .{ -7.8539815, .{ -1, 0 } } }) |c| {
        try testing.expectEqual(c[1], try parsedAxis(c[0], "rad"));
        const near = try parsedAxis(std.math.nextAfter(f32, c[0], inf), "rad");
        try testing.expect(near[0] != 0 and near[1] != 0);
    }
    for ([_]struct { f32, []const u8 }{ .{ 0.000001, "deg" }, .{ -0.000001, "deg" }, .{ 3600.0005, "deg" }, .{ 36000.003, "deg" }, .{ 16777216, "rad" } }) |c| {
        const near = try parsedAxis(c[0], c[1]);
        try testing.expect(near[0] != 0 and near[1] != 0);
    }
}

fn parsedAxis(number: f32, unit: []const u8) ![2]f32 {
    var text: [96]u8 = undefined;
    const css = try std.fmt.bufPrint(&text, "linear-gradient({d}{s}, red, blue)", .{ number, unit });
    errdefer std.debug.print("{s}\n", .{css});
    const parsed = linear_gradient.parseLinearGradient(css, black, .{}) orelse return error.NotParsed;
    const axis = parsed.direction.resolveAxis(100, 1);
    return .{ axis.dx, axis.dy };
}

fn expectAllBlue(width: u32, height: u32, stops: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{stops});
    var text: [64]u8 = undefined;
    var p = try painted(width, height, try std.fmt.bufPrint(&text, "linear-gradient({s})", .{stops}), white);
    defer p.deinit();
    for (0..height) |y| for (0..width) |x| try testing.expectEqual([3]u8{ 0, 0, 255 }, p.at(x, y));
}

test "several stops, transparent ones, and stripes" {
    {
        var p = try painted(80, 60, "linear-gradient(to bottom, #ff0000 0%, #00ff00 50%, #0000ff 100%)", white);
        defer p.deinit();
        const top = p.at(40, 2);
        const middle = p.at(40, 30);
        const bottom = p.at(40, 57);
        try testing.expect(top[0] > 200 and top[1] < 60);
        try testing.expect(middle[1] > 200 and middle[0] < 40 and middle[2] < 40);
        try testing.expect(bottom[2] > 200 and bottom[1] < 60);
    }
    {
        var p = try painted(80, 40, "linear-gradient(to right, rgba(255, 0, 0, 1), rgba(255, 0, 0, 0))", .rgb(0x00ff00));
        defer p.deinit();
        const left = p.at(2, 20);
        const right = p.at(77, 20);
        try testing.expect(left[0] > 220 and left[1] < 40);
        try testing.expect(right[1] > 220 and right[0] < 40);
    }
    {
        var p = try painted(80, 20, "repeating-linear-gradient(0.25turn, #000000 0px, #000000 10px, #ffffff 10px, #ffffff 20px)", .rgb(0x00ff00));
        defer p.deinit();
        for ([_]usize{ 5, 15, 25, 35, 45, 55, 65, 75 }, 0..) |x, i| try testing.expectEqual(@as(u8, if (i % 2 == 0) 0 else 255), p.at(x, 10)[0]);
        // The same stripes start before the first stop.
        var q = try painted(80, 20, "repeating-linear-gradient(0.25turn, #000000 40px, #000000 50px, #ffffff 50px, #ffffff 60px)", .rgb(0x00ff00));
        defer q.deinit();
        for ([_]usize{ 5, 15, 25, 35, 45, 55, 65, 75 }) |x| try testing.expectEqual(p.at(x, 10), q.at(x, 10));
    }
}

test "circles, ellipses and rings" {
    {
        var p = try painted(80, 80, "radial-gradient(circle closest-side, #ff0000 0%, #0000ff 100%)", white);
        defer p.deinit();
        const centre = p.at(40, 40);
        const edge = p.at(78, 40);
        try testing.expect(centre[0] > 235 and centre[2] < 20);
        try testing.expect(edge[2] > 235 and edge[0] < 20);
        const right = p.at(60, 40);
        const below = p.at(40, 60);
        try testing.expect(@abs(@as(i16, right[0]) - below[0]) <= 3);
        try testing.expect(@abs(@as(i16, right[2]) - below[2]) <= 3);
    }
    {
        var p = try painted(100, 40, "radial-gradient(ellipse closest-side at 30% 50%, #00ff00 0%, #000000 100%)", white);
        defer p.deinit();
        const centre = p.at(30, 20);
        try testing.expect(centre[1] > 230 and centre[0] < 20);
        try testing.expectEqual([3]u8{ 0, 0, 0 }, p.at(95, 20));
        // Half as high as it is wide.
        try testing.expect(@abs(@as(i16, p.at(44, 20)[1]) - p.at(30, 30)[1]) <= 14);
    }
    {
        var p = try painted(80, 80, "repeating-radial-gradient(circle, #000000 0px, #000000 8px, #ffffff 8px, #ffffff 16px)", .rgb(0x00ff00));
        defer p.deinit();
        try testing.expectEqual(0, p.at(44, 40)[0]);
        try testing.expectEqual(255, p.at(52, 40)[0]);
        try testing.expectEqual(0, p.at(60, 40)[0]);
    }
    {
        // Without a radius there is only the last colour.
        var p = try painted(40, 20, "radial-gradient(circle 0px, #ff0000, #0000ff)", white);
        defer p.deinit();
        try testing.expectEqual([3]u8{ 0, 0, 255 }, p.at(20, 10));
    }
}

test "lengths of stops lie along the horizontal radius" {
    // CSS Images 3, section 3.2.2: the ray points to the right. Chrome paints the same.
    const red: [3]u8 = .{ 255, 0, 0 };
    const blue: [3]u8 = .{ 0, 0, 255 };
    for ([_]struct { []const u8, [2]f32 }{
        .{ "radial-gradient(20px 80px, red 10px, blue 10px)", .{ 10, 40 } },
        .{ "radial-gradient(80px 20px, red 10px, blue 10px)", .{ 10, 2.5 } },
        .{ "radial-gradient(20px 80px, red 50%, blue 50%)", .{ 10, 40 } },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        var p = try painted(100, 180, c[0], white);
        defer p.deinit();
        try testing.expectEqual(red, p.at(55, 90));
        for (50..100) |x| try testing.expectEqual(if (@as(f32, @floatFromInt(x - 50)) < c[1][0]) red else blue, p.at(x, 90));
        for (90..180) |y| {
            const d = @as(f32, @floatFromInt(y - 90)) + 0.5;
            if (@abs(d - c[1][1]) > 1) try testing.expectEqual(if (d < c[1][1]) red else blue, p.at(50, y));
        }
    }
    // Rings of 3 pixels to the right are four times as high in a tall ellipse, and a quarter in a wide one.
    for ([_]struct { []const u8, usize }{
        .{ "repeating-radial-gradient(10px 40px, red 0, red 3px, blue 3px, blue 6px)", 12 },
        .{ "repeating-radial-gradient(40px 10px, red 0, red 8px, blue 8px, blue 16px)", 2 },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        var p = try painted(101, 181, c[0], white);
        defer p.deinit();
        const wide: usize = if (c[1] == 12) 3 else 8;
        for (0..6) |ring| {
            const want = if (ring % 2 == 0) red else blue;
            try testing.expectEqual(want, p.at(50 + ring * wide + wide / 2, 90));
            try testing.expectEqual(want, p.at(50, 90 + ring * c[1] + c[1] / 2));
        }
    }
}

test "gradients without sense paint nothing, or a colour, but never fail" {
    const wild = [_]f32{ nan, inf, -inf, huge, -huge, 1e20, -3, 0, 1e-30 };
    var picture: Picture = try .init(12, 9, white);
    defer picture.deinit();
    for (wild) |a| for (wild) |b| {
        const stops = [_]Stop{ .{ .color = black, .pos = .{ .px = a } }, .{ .color = white }, .{ .color = black, .pos = .{ .percent = b } } };
        for ([_]bool{ false, true }) |repeating| {
            var linear: LinearGradient = try .init(.{ .angle_rad = a }, &stops);
            linear.repeating = repeating;
            var radial: RadialGradient = try .init(.ellipse, .{ .explicit_ellipse = .{ .rx = .{ .px = a }, .ry = .{ .percent = b } } }, &stops);
            radial.repeating = repeating;
            radial.pos_x = .{ .percent = b };
            radial.pos_y = .{ .px = a };
            for ([_]gradient.Gradient{ .{ .linear = linear }, .{ .radial = radial } }) |g| for (wild ++ [_]f32{1}) |c| {
                paint_gradient.fillGradient(&picture.canvas, .{ .x = c, .y = 1, .w = 30, .h = 30 }, .{}, &g, .{ .opacity = c });
                paint_gradient.fillGradient(&picture.canvas, .{ .w = c, .h = 30 }, .{}, &g, .{});
            };
        }
    };
    picture.clear(white);
    var without_line: LinearGradient = try .init(.{ .angle_rad = nan }, &.{ .{ .color = black }, .{ .color = black } });
    paint_gradient.fillGradient(&picture.canvas, .{ .w = 12, .h = 9 }, .{}, &.{ .linear = without_line }, .{});
    without_line.stop_count = 0;
    without_line.direction = .{ .angle_rad = 0 };
    paint_gradient.fillGradient(&picture.canvas, .{ .w = 12, .h = 9 }, .{}, &.{ .linear = without_line }, .{});
    for (picture.pixels) |v| try testing.expectEqual(255, v);
}
