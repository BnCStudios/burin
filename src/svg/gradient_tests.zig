//! Gradients on boxes without area, tiny boxes, and lengths and distances that
//! single precision cannot hold.

const std = @import("std");
const root = @import("root.zig");

const gpa = std.testing.allocator;

const stops = "<stop stop-color='red'/><stop offset='1' stop-color='blue'/>";

/// `share` is how far a pixel is from red to blue.
const Expected = struct { u32, u32, f64 };

fn expectShares(source: []const u8, size: ?u32, expected: []const Expected) !void {
    errdefer std.debug.print("{s}\n", .{source});
    var image = try root.renderSvg(gpa, source, size, size, .{});
    defer image.deinit();
    for (expected) |e| {
        const c = image.getPixel(e[0], e[1]);
        errdefer std.debug.print("({d}, {d}) is {any}, not {d}\n", .{ e[0], e[1], c, e[2] });
        try std.testing.expectEqual(@as(u8, 255), c.a);
        try std.testing.expectEqual(@as(u8, 0), c.g);
        try std.testing.expectApproxEqAbs(255.0 * (1.0 - e[2]), @as(f64, @floatFromInt(c.r)), 1.5);
        try std.testing.expectApproxEqAbs(255.0 * e[2], @as(f64, @floatFromInt(c.b)), 1.5);
    }
}

fn expectEmpty(source: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    var image = try root.renderSvg(gpa, source, null, null, .{});
    defer image.deinit();
    try std.testing.expect(std.mem.allEqual(u8, image.pixels, 0));
}

test "a gradient in units of a box without area paints nothing" {
    inline for (.{
        "<linearGradient id='g'>" ++ stops ++ "</linearGradient>",
        "<linearGradient id='g' y2='1' spreadMethod='repeat'>" ++ stops ++ "</linearGradient>",
        "<radialGradient id='g'>" ++ stops ++ "</radialGradient>",
        "<linearGradient id='g'><stop stop-color='red'/></linearGradient>",
    }) |gradient| inline for (.{
        "<path d='M0 5H40' ",
        "<path d='M20 0V10' ",
        "<path d='M20 5h0' ",
        "<path d='M0 5H40' stroke-dasharray='5' ",
        "<line x1='0' y1='5' x2='40' y2='5' ",
        "<polyline points='0,5 40,5 9,5' ",
    }) |shape| {
        try expectEmpty("<svg width='40' height='10'>" ++ gradient ++ shape ++ "fill='url(#g)' stroke='url(#g)' stroke-width='4' stroke-linecap='round'/></svg>");
    };
    // In user space it needs no box, and an almost level line has one.
    const user = "<svg width='40' height='10'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='40'>" ++ stops ++ "</linearGradient>";
    try expectShares(user ++ "<path d='M0 5H40' stroke='url(#g)' stroke-width='4'/></svg>", null, &.{ .{ 0, 5, 0.5 / 40.0 }, .{ 20, 5, 20.5 / 40.0 }, .{ 39, 5, 39.5 / 40.0 } });
    const box = "<svg width='40' height='10'><linearGradient id='g'>" ++ stops ++ "</linearGradient>";
    try expectShares(box ++ "<path d='M0 5L40 5.00001' stroke='url(#g)' stroke-width='4'/></svg>", null, &.{ .{ 0, 5, 0.5 / 40.0 }, .{ 20, 5, 20.5 / 40.0 }, .{ 39, 5, 39.5 / 40.0 } });
}

test "a gradient in units of a tiny box spans it" {
    const across: []const Expected = &.{ .{ 0, 20, 0.5 / 40.0 }, .{ 20, 5, 20.5 / 40.0 }, .{ 39, 35, 39.5 / 40.0 } };
    const down: []const Expected = &.{ .{ 20, 0, 0.5 / 40.0 }, .{ 5, 20, 20.5 / 40.0 }, .{ 35, 39, 39.5 / 40.0 } };
    inline for (.{ .{ "", across }, .{ "x2='0' y2='1'", down } }) |case| {
        const gradient = "<linearGradient id='g' " ++ case[0] ++ ">" ++ stops ++ "</linearGradient>";
        inline for (.{ ".00001", ".000002" }) |size| {
            try expectShares("<svg width='40' height='40' viewBox='0 0 " ++ size ++ " " ++ size ++ "'>" ++ gradient ++
                "<rect width='" ++ size ++ "' height='" ++ size ++ "' fill='url(#g)'/></svg>", null, case[1]);
        }
        // Tiny along one side.
        try expectShares("<svg width='40' height='40'>" ++ gradient ++ "<rect width='40' height='.000004' transform='scale(1 1e7)' fill='url(#g)'/></svg>", null, case[1]);
        try expectShares("<svg width='40' height='40'>" ++ gradient ++ "<rect width='.000004' height='40' transform='scale(1e7 1)' fill='url(#g)'/></svg>", null, case[1]);
    }
}

test "a gradient in units of a box wider than single precision holds" {
    try expectShares("<svg width='3e38' height='3e38'><linearGradient id='g'>" ++ stops ++ "</linearGradient>" ++
        "<polygon points='-3e38,0 3e38,0 3e38,3e38 -3e38,3e38' fill='url(#g)'/></svg>", 24, &.{ .{ 0, 9, 24.5 / 48.0 }, .{ 23, 9, 47.5 / 48.0 } });
}

test "gradient percentages that only fit into double precision" {
    const user = "id='g' gradientUnits='userSpaceOnUse' ";
    const far = 23.5 / 48.0;
    inline for (.{
        .{ "<linearGradient " ++ user ++ "x1='0' x2='200%'>", 0.5 / 48.0, far },
        .{ "<linearGradient " ++ user ++ "x1='-200%' x2='200%'>", 0.5 + 0.25 / 48.0, 0.5 + far / 2.0 },
        .{ "<linearGradient " ++ user ++ "x1='200%' x2='400%' spreadMethod='reflect'>", 1.0 - 0.5 / 48.0, 1.0 - far },
        .{ "<radialGradient " ++ user ++ "cx='0' cy='0' r='200%'>", @sqrt(2.0) * 0.5 / 48.0, @sqrt(2.0) * far },
        // The focal point is at three quarters of the radius, on the line of the pixels.
        .{ "<radialGradient " ++ user ++ "cx='0' cy='0' r='200%' fx='-106.0660172%' fy='-106.0660172%'>", (1.5 + @sqrt(2.0) * 0.5 / 24.0) / 3.5, (1.5 + @sqrt(2.0) * 23.5 / 24.0) / 3.5 },
    }) |case| {
        const end = if (case[0][1] == 'l') "</linearGradient>" else "</radialGradient>";
        try expectShares("<svg width='3e38' height='3e38'>" ++ case[0] ++ stops ++ end ++ "<rect width='100%' height='100%' fill='url(#g)'/></svg>", 24, &.{
            .{ 0, 0, case[1] }, .{ 23, 23, case[2] },
        });
    }
}

test "repeated gradients keep their place far from their start" {
    const user = "id='g' gradientUnits='userSpaceOnUse' ";
    inline for (.{
        .{ "<linearGradient " ++ user ++ "x1='-16777216' x2='-16777212' spreadMethod='repeat'>", 0.125, 0.375, 0.875, 0.125 },
        .{ "<linearGradient " ++ user ++ "x1='-16777216' x2='-16777212' spreadMethod='reflect'>", 0.125, 0.375, 0.875, 0.875 },
        .{ "<linearGradient " ++ user ++ "x1='0' x2='4' gradientTransform='translate(-16777216)' spreadMethod='repeat'>", 0.125, 0.375, 0.875, 0.125 },
        .{ "<radialGradient " ++ user ++ "cx='-16777216' cy='.5' r='4' spreadMethod='repeat'>", 0.125, 0.375, 0.875, 0.125 },
        // Five units from the focal point to the circle.
        .{ "<radialGradient " ++ user ++ "cx='-16777216' cy='.5' r='4' fx='-16777217' spreadMethod='repeat'>", 0.5, 0.7, 0.1, 0.3 },
    }) |case| {
        const end = if (case[0][1] == 'l') "</linearGradient>" else "</radialGradient>";
        try expectShares("<svg width='24' height='24'>" ++ case[0] ++ stops ++ end ++ "<rect width='24' height='24' fill='url(#g)'/></svg>", null, &.{
            .{ 0, 0, case[1] }, .{ 1, 0, case[2] }, .{ 3, 0, case[3] }, .{ 4, 0, case[4] },
        });
    }
}

test "a repeated gradient starts again just where a period ends" {
    // Every pixel is a whole number of periods from the start.
    inline for (.{ "0' x2='.1", "0' x2='.02", "0' x2='0' y2='.1", "0' x2='-.1" }) |ends| {
        try expectShares("<svg width='24' height='24'><linearGradient id='g' gradientUnits='userSpaceOnUse' x1='" ++ ends ++ "' spreadMethod='repeat'>" ++ stops ++
            "</linearGradient><rect width='24' height='24' fill='url(#g)'/></svg>", null, &.{ .{ 0, 0, 0 }, .{ 4, 4, 0 }, .{ 7, 7, 0 }, .{ 22, 22, 0 }, .{ 23, 23, 0 } });
    }
    try expectShares("<svg width='24' height='24'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='.3' spreadMethod='repeat'>" ++ stops ++
        "</linearGradient><rect width='24' height='24' fill='url(#g)'/></svg>", null, &.{ .{ 1, 0, 0 }, .{ 4, 0, 0 }, .{ 7, 0, 0 }, .{ 22, 0, 0 } });
}

test "a repeated gradient starts again just where a period ends, whatever moves it" {
    // Half of the scale is a period, and the center of the pixel `at` a whole one.
    inline for (.{ .{ "3", 1 }, .{ "7", 3 }, .{ "11", 5 }, .{ "25", 12 }, .{ "47", 23 } }) |case| {
        const gradient = "<svg width='24' height='24'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='.5' spreadMethod='repeat' ";
        const rest = ">" ++ stops ++ "</linearGradient><rect width='24' height='24' fill='url(#g)' ";
        const expected: []const Expected = &.{ .{ 0, 0, 1.0 / @as(f64, @floatFromInt(2 * case[1] + 1)) }, .{ case[1], 0, 0 }, .{ case[1], 23, 0 } };
        try expectShares(gradient ++ "gradientTransform='scale(" ++ case[0] ++ ")'" ++ rest ++ "/></svg>", null, expected);
        try expectShares(gradient ++ rest ++ "transform='scale(" ++ case[0] ++ ")'/></svg>", null, expected);
        // Downwards, by a matrix that also turns.
        const down: []const Expected = &.{ .{ 0, 0, 1.0 / @as(f64, @floatFromInt(2 * case[1] + 1)) }, .{ 0, case[1], 0 }, .{ 23, case[1], 0 } };
        try expectShares(gradient ++ "gradientTransform='matrix(0 " ++ case[0] ++ " -" ++ case[0] ++ " 0 0 0)'" ++ rest ++ "/></svg>", null, down);
    }
    // Two that turn, of the gradient and of the shape.
    try expectShares("<svg width='24' height='24'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='.5' spreadMethod='repeat' gradientTransform='matrix(2 -1 -1 -2 0 0)'>" ++ stops ++
        "</linearGradient><rect width='24' height='24' fill='url(#g)' transform='matrix(2 1 -1 2 0 0)'/></svg>", null, &.{.{ 2, 6, 0 }});
}

test "a repeated gradient starts again where a period ends, though its lengths are rounded" {
    const start = "<svg width='120' height='2'><linearGradient id='g' gradientUnits='userSpaceOnUse' ";
    const end = "</linearGradient><rect width='120' height='2' fill='url(#g)'/></svg>";
    // 1.5 is three times five times .1, and 100.5 four times .1 after 100.1.
    try expectShares(start ++ "x2='.1' gradientTransform='scale(5)' spreadMethod='repeat'>" ++ stops ++ end, null, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0, 0 }, .{ 23, 0, 0 } });
    try expectShares(start ++ "x1='100.1' x2='100.2' spreadMethod='repeat'>" ++ stops ++ end, null, &.{ .{ 100, 0, 0 }, .{ 99, 0, 0 } });
    try expectShares("<svg width='120' height='2'><radialGradient id='g' gradientUnits='userSpaceOnUse' cx='100.1' cy='.5' r='.1' spreadMethod='repeat'>" ++ stops ++
        "</radialGradient><rect width='120' height='2' fill='url(#g)'/></svg>", null, &.{ .{ 100, 0, 0 }, .{ 99, 0, 0 } });

    // Stops that share an offset have an edge there in the other ways to spread as well.
    const edges = "<stop stop-color='red'/><stop offset='1' stop-color='red'/><stop offset='1' stop-color='blue'/>";
    try expectShares(start ++ "x2='.1' gradientTransform='scale(5)' spreadMethod='reflect'>" ++ edges ++ end, null, &.{.{ 1, 0, 1 }});
    // The end of the gradient lies on the same line across it as 1.5, .5.
    try expectShares(start ++ "x2='.3' y2='.9'>" ++ edges ++ end, null, &.{ .{ 1, 0, 1 }, .{ 0, 0, 0 } });
}

test "an offset just beside the edge of a period stays there" {
    const start = "<svg width='2' height='2'><linearGradient id='g' gradientUnits='userSpaceOnUse' gradientTransform='scale(.5)' ";
    const end = "</linearGradient><rect width='2' height='2' fill='url(#g)'/></svg>";
    // The first pixel is at 1.
    inline for (.{ .{ "1.00000002", 1, 0 }, .{ "1.0000000000001", 1, 0 }, .{ ".99999998", 0, 1 }, .{ ".9999999999999", 0, 1 } }) |case| {
        try expectShares(start ++ "spreadMethod='repeat' x2='" ++ case[0] ++ "'>" ++ stops ++ end, null, &.{.{ 0, 0, case[1] }});
        const edges = "<stop stop-color='red'/><stop offset='1' stop-color='red'/><stop offset='1' stop-color='blue'/>";
        try expectShares(start ++ "x2='" ++ case[0] ++ "'>" ++ edges ++ end, null, &.{.{ 0, 0, case[2] }});
    }
}

test "an offset just before the edge of a period stays there far from zero" {
    // The pixel is a ten-thousand-millionth of a period before the edge, or after it.
    inline for (.{ .{ "1001.5000000001", 1 }, .{ "1001.4999999999", 0 } }) |case| {
        try expectShares("<svg width='1002' height='1'><linearGradient id='g' gradientUnits='userSpaceOnUse' x1='1000.5' x2='" ++ case[0] ++ "' spreadMethod='repeat'>" ++ stops ++
            "</linearGradient><rect width='1002' height='1' fill='url(#g)'/></svg>", null, &.{.{ 1001, 0, case[1] }});
    }
}

test "an offset just before stops that share one has the color before them" {
    const start = "<svg width='1' height='1'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='";
    const end = "'><stop stop-color='red'/><stop offset='.5' stop-color='red'/><stop offset='.5' stop-color='blue'/><stop offset='1' stop-color='blue'/>" ++
        "</linearGradient><rect width='1' height='1' fill='url(#g)'/></svg>";
    try expectShares(start ++ "1.00000002" ++ end, null, &.{.{ 0, 0, 0 }});
    try expectShares(start ++ "1" ++ end, null, &.{.{ 0, 0, 1 }});
    try expectShares(start ++ ".99999998" ++ end, null, &.{.{ 0, 0, 1 }});
}

test "stops that share an offset keep their edge many periods on" {
    // The pixels are 87.5 and 122.5 periods from the start.
    const edges = "<stop stop-color='red'/><stop offset='.5' stop-color='red'/><stop offset='.5' stop-color='blue'/><stop offset='1' stop-color='blue'/>";
    try expectShares("<svg width='130' height='1'><linearGradient id='g' gradientUnits='userSpaceOnUse' x1='100' x2='100.2' spreadMethod='repeat'>" ++ edges ++
        "</linearGradient><rect width='130' height='1' fill='url(#g)'/></svg>", null, &.{ .{ 117, 0, 1 }, .{ 124, 0, 1 } });
}

test "a pixel that only just misses a stop has no color outside the two around it" {
    // The first pixel is at .5, which passes for the second stop but not for the third.
    var image = try root.renderSvg(gpa, "<svg width='1' height='1'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='1'>" ++
        "<stop stop-color='#808080'/><stop offset='.5000000000000008' stop-color='#808080'/><stop offset='.500000000000001' stop-color='#fff'/>" ++
        "</linearGradient><rect width='1' height='1' fill='url(#g)'/></svg>", null, null, .{});
    defer image.deinit();
    const c = image.getPixel(0, 0);
    try std.testing.expectEqual([4]u8{ 128, 128, 128, 255 }, [4]u8{ c.r, c.g, c.b, c.a });
}

test "a pixel just where stops share an offset has the color after them" {
    // Few of these offsets are exact in either precision.
    inline for (.{ .{ ".4", "1.25", 0 }, .{ ".1", "5", 0 }, .{ ".3", "5", 1 }, .{ "35%", "10", 3 }, .{ "70%", "5", 3 }, .{ "95%", "10", 9 } }) |case| {
        inline for (.{ "pad", "repeat", "reflect" }) |spread| {
            const start = "<svg width='10' height='2'><linearGradient id='g' gradientUnits='userSpaceOnUse' x2='" ++ case[1] ++ "' spreadMethod='" ++ spread ++ "'>";
            const edge = "<stop stop-color='red'/><stop offset='" ++ case[0] ++ "' stop-color='red'/><stop offset='" ++ case[0] ++ "' stop-color='blue'/>";
            try expectShares(start ++ edge ++ "</linearGradient><rect width='10' height='2' fill='url(#g)'/></svg>", null, &.{.{ case[2], 0, 1 }});
            if (case[2] > 0) try expectShares(start ++ edge ++ "</linearGradient><rect width='10' height='2' fill='url(#g)'/></svg>", null, &.{.{ case[2] - 1, 0, 0 }});
        }
    }
}
