//! Dashes, caps of lines without length, and how smooth curves are.

const std = @import("std");
const root = @import("root.zig");
const path = root.path;
const Matrix = root.transform.Matrix;

const gpa = std.testing.allocator;

const Expected = struct { u32, u32, u8 };

fn expectAlphas(source: []const u8, expected: []const Expected) !void {
    errdefer std.debug.print("{s}\n", .{source});
    var image = try root.renderSvg(gpa, source, null, null, .{});
    defer image.deinit();
    for (expected) |e| {
        errdefer std.debug.print("alpha at ({d}, {d})\n", .{ e[0], e[1] });
        try std.testing.expectEqual(e[2], image.getPixel(e[0], e[1]).a);
    }
}

fn stroked(comptime d: []const u8, comptime attrs: []const u8) []const u8 {
    return "<svg width='60' height='40'><path d='" ++ d ++ "' stroke='red' " ++ attrs ++ "/></svg>";
}

test "a dash pattern that needs too many points is an error" {
    const source = comptime stroked("M0 5H10", "stroke-dasharray='1 1'");
    // Five dashes with two points each.
    var image = try root.renderSvg(gpa, source, null, null, .{ .max_total_points = 10 });
    image.deinit();
    for ([_]usize{ 2, 8, 9 }) |points| {
        try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, source, null, null, .{ .max_total_points = points }));
    }
}

test "a dash pattern too short to draw is an error" {
    const documents = .{
        stroked("M0 5H10", "stroke-dasharray='0 .000001'"),
        stroked("M0 5H10", "stroke-dasharray='.000001'"),
        stroked("M0 5H1e20", "stroke-dasharray='1 1'"),
        stroked("M-3e38 5H3e38", "stroke-dasharray='1 1'"),
    };
    inline for (documents) |source| {
        try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, source, null, null, .{}));
    }
    // It does not matter where nothing is dashed.
    try expectAlphas(comptime stroked("M9 9", "stroke-dasharray='0 .000001'"), &.{.{ 9, 9, 0 }});
}

test "dashes without length are dots" {
    // At 4, 12, 20 and 28; the end of the line begins none.
    const line = "stroke-width='4' stroke-dasharray='0 8' ";
    try expectAlphas(comptime stroked("M4 5H36", line ++ "stroke-linecap='round'"), &.{
        .{ 4, 5, 255 }, .{ 12, 5, 255 }, .{ 11, 4, 255 }, .{ 28, 5, 255 }, .{ 8, 5, 0 }, .{ 16, 5, 0 }, .{ 36, 5, 0 },
    });
    try expectAlphas(comptime stroked("M4 5H36", line ++ "stroke-linecap='square'"), &.{
        .{ 10, 3, 255 }, .{ 13, 6, 255 }, .{ 9, 5, 0 }, .{ 14, 5, 0 }, .{ 12, 7, 0 }, .{ 36, 5, 0 },
    });
    try expectAlphas(comptime stroked("M4 5H36", line), &.{ .{ 4, 5, 0 }, .{ 12, 5, 0 }, .{ 28, 5, 0 } });
}

test "square dots turn with the path" {
    // Half a diagonal of 7.07 along both axes.
    try expectAlphas(comptime stroked("M20 20L40 40", "stroke-width='10' stroke-dasharray='0 99' stroke-linecap='square'"), &.{
        .{ 25, 19, 255 }, .{ 25, 20, 255 }, .{ 14, 20, 255 }, .{ 19, 14, 255 }, .{ 24, 24, 0 }, .{ 15, 15, 0 }, .{ 28, 20, 0 },
    });
}

test "short lines turn square caps" {
    // The diamond of the test above around (20, 20), not a square from 15 to 25.
    const diamond: []const Expected = &.{
        .{ 25, 19, 255 }, .{ 25, 20, 255 }, .{ 14, 20, 255 }, .{ 19, 14, 255 }, .{ 24, 24, 0 }, .{ 15, 15, 0 }, .{ 15, 24, 0 }, .{ 24, 15, 0 },
    };
    const square = "stroke-width='10' stroke-linecap='square' ";
    inline for (.{
        "M20 20l.00001 .00001",
        "M20 20l0 0l.00001 .00001",
        "M20 20l.00001 .00001z",
        "M20 20q.00001 .00001 .00001 .00001",
        "M20 20c0 0 0 0 .00001 .00001",
        "M20 20a5 5 0 0 1 .000005 .000005",
    }) |d| {
        try expectAlphas(comptime stroked(d, square), diamond);
        // The first dash is as short, or has no length.
        try expectAlphas(comptime stroked(d, square ++ "stroke-dasharray='5'"), diamond);
        try expectAlphas(comptime stroked(d, square ++ "stroke-dasharray='0 5'"), diamond);
    }
    // Its square is nothing in single precision.
    try expectAlphas(comptime stroked("M0 0l1e-30 1e-30", square ++ "transform='translate(20 20)'"), diamond);
    // Without length it stays upright.
    try expectAlphas(comptime stroked("M20 20l0 0", square), &.{ .{ 24, 24, 255 }, .{ 15, 15, 255 }, .{ 25, 20, 0 }, .{ 14, 20, 0 } });

    // At the ends of a longer line: half of the diamond on the outer side.
    try expectAlphas(comptime stroked("M20 20l.00001 .00001H40", square), &.{ .{ 14, 20, 255 }, .{ 15, 15, 0 }, .{ 44, 24, 255 } });
    try expectAlphas(comptime stroked("M0 20H20l.00001 .00001", square), &.{ .{ 25, 19, 255 }, .{ 24, 24, 0 }, .{ 10, 15, 255 } });
    try expectAlphas(comptime stroked("M20 20l.00001 .00001H40", square ++ "stroke-dasharray='4 99'"), &.{ .{ 14, 20, 255 }, .{ 15, 15, 0 }, .{ 28, 24, 255 } });
    try expectAlphas(comptime stroked("M0 20H20l.00001 .00001", square ++ "stroke-dasharray='99'"), &.{ .{ 25, 19, 255 }, .{ 24, 24, 0 } });
}

test "a dash that ends at the start leaves no dot" {
    try expectAlphas(comptime stroked("M10 5H50", "stroke-width='4' stroke-linecap='round' stroke-dasharray='10' stroke-dashoffset='10'"), &.{
        .{ 10, 5, 0 }, .{ 25, 5, 255 },
    });
}

test "a tiny dash that ends at the start leaves no dot either" {
    try expectAlphas(comptime stroked("M10 5H50", "stroke-width='4' stroke-linecap='round' stroke-dasharray='.000005 10' stroke-dashoffset='.000005'"), &.{
        .{ 10, 5, 0 }, .{ 20, 5, 255 },
    });
}

test "a dash without length at the start is a dot, however its offset is rounded" {
    // The dot at 10 lies 1.2 and 2.4 into the pattern, whose sum is not quite 3.6. The next dashes begin at 20.
    inline for (.{ "3.6", "-10", "17.2", "-23.6", "3.5999999", "3.6000001" }) |offset| {
        try expectAlphas(comptime stroked("M10 5H50", "stroke-width='4' stroke-linecap='round' stroke-dasharray='1.2 2.4 0 10' stroke-dashoffset='" ++ offset ++ "'"), &.{
            .{ 10, 5, 255 }, .{ 9, 5, 255 }, .{ 13, 5, 0 }, .{ 16, 5, 0 }, .{ 20, 5, 255 }, .{ 24, 5, 255 },
        });
    }
}

test "a tiny dash at the start is a dot, however its offset is rounded" {
    // Both offsets put the start of the tiny dash at 10, though 1.2 and 2.4 are not quite 3.6.
    inline for (.{ "3.6", "-10.000005" }) |offset| {
        try expectAlphas(comptime stroked("M10 5H50", "stroke-width='4' stroke-linecap='round' stroke-dasharray='1.2 2.4 .000005 10' stroke-dashoffset='" ++ offset ++ "'"), &.{
            .{ 10, 5, 255 }, .{ 9, 5, 255 }, .{ 13, 5, 0 }, .{ 16, 5, 0 }, .{ 20, 5, 255 }, .{ 24, 5, 255 },
        });
    }
    // And here its end.
    inline for (.{ "3.600005", "-10" }) |offset| {
        try expectAlphas(comptime stroked("M10 5H50", "stroke-width='4' stroke-linecap='round' stroke-dasharray='1.2 2.4 .000005 10' stroke-dashoffset='" ++ offset ++ "'"), &.{
            .{ 10, 5, 0 }, .{ 9, 5, 0 }, .{ 20, 5, 255 }, .{ 24, 5, 255 },
        });
    }
}

test "subpaths without length have caps" {
    inline for (.{ "M10 10L10 10", "M10 10Z", "M10 10h0", "M10 10C10 10 10 10 10 10" }) |d| {
        try expectAlphas(comptime stroked(d, "stroke-width='8' stroke-linecap='square'"), &.{
            .{ 6, 6, 255 }, .{ 13, 13, 255 }, .{ 5, 10, 0 }, .{ 14, 10, 0 },
        });
        try expectAlphas(comptime stroked(d, "stroke-width='8' stroke-linecap='round'"), &.{
            .{ 10, 10, 255 }, .{ 7, 10, 255 }, .{ 6, 6, 0 },
        });
        try expectAlphas(comptime stroked(d, "stroke-width='8'"), &.{.{ 10, 10, 0 }});
    }
    try expectAlphas("<svg width='20' height='20'><line x1='10' y1='10' x2='10' y2='10' stroke='red' stroke-width='8' stroke-linecap='round'/></svg>", &.{
        .{ 10, 10, 255 }, .{ 6, 6, 0 },
    });
    // A subpath that only moves is not drawn.
    inline for (.{ "M10 10", "M10 10M30 30H40" }) |d| {
        try expectAlphas(comptime stroked(d, "stroke-width='8' stroke-linecap='round'"), &.{.{ 10, 10, 0 }});
    }
    // The dash pattern applies to its one point.
    const dashed = "stroke-width='8' stroke-linecap='round' stroke-dasharray='5' ";
    try expectAlphas(comptime stroked("M10 10Z", dashed), &.{.{ 10, 10, 255 }});
    try expectAlphas(comptime stroked("M10 10Z", dashed ++ "stroke-dashoffset='5'"), &.{.{ 10, 10, 0 }});
}

fn expectDashes(comptime list: []const u8, on: []const u32, off: []const u32) !void {
    const source = "<svg width='60' height='10'><path d='M0 5H60' stroke='red' stroke-width='4' stroke-dasharray='" ++ list ++ "'/></svg>";
    errdefer std.debug.print("{s}\n", .{source});
    var image = try root.renderSvg(gpa, source, null, null, .{});
    defer image.deinit();
    for (on) |x| try std.testing.expectEqual(@as(u8, 255), image.getPixel(x, 5).a);
    for (off) |x| try std.testing.expectEqual(@as(u8, 0), image.getPixel(x, 5).a);
}

test "each dash length has a unit of its own" {
    try expectDashes("5px,3px", &.{ 2, 8, 12, 17 }, &.{ 5, 7, 13, 15 });
    try expectDashes(" 5PX 3 ", &.{ 2, 8, 12, 17 }, &.{ 5, 7, 13, 15 });
    try expectDashes("3pc , .125in", &.{ 0, 47 }, &.{ 48, 59 });
    // Half of the diagonal of 60 by 10 over root two, which is 21.5.
    try expectDashes("50%", &.{ 0, 20, 44, 59 }, &.{ 22, 42 });
}

fn expectSame(a: []const u8, b: []const u8) !void {
    errdefer std.debug.print("{s}\n{s}\n", .{ a, b });
    var first = try root.renderSvg(gpa, a, null, null, .{});
    defer first.deinit();
    var second = try root.renderSvg(gpa, b, null, null, .{});
    defer second.deinit();
    try std.testing.expectEqualSlices(u8, first.pixels, second.pixels);
}

/// A square with sides of 20 that starts at (10, 10), its stroke 8 wide.
const square_path = "M10 10H30V30H10Z";
const wide = "fill='none' stroke-width='8' ";

test "a dash as long as a closed path joins at its start" {
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-dasharray='100 10'"), &.{
        .{ 6, 6, 255 }, .{ 7, 7, 255 }, .{ 8, 8, 255 }, .{ 5, 5, 0 }, .{ 33, 33, 255 }, .{ 20, 20, 0 },
    });
    inline for (.{ square_path, "M10 10H30V30H10V10Z", "M10 10V30H30V10Z", "M20 6L34 30H9Z", "M10 20A10 10 0 0 1 30 20A10 10 0 0 1 10 20Z" }) |d| {
        inline for (.{ "miter", "round", "bevel" }) |join| {
            const attrs = wide ++ "stroke-linecap='square' stroke-linejoin='" ++ join ++ "' ";
            // The last two are 30 into the dash, and one whole pattern early.
            inline for (.{ "100 10", "200 5' stroke-dashoffset='30", "100 10' stroke-dashoffset='-110" }) |dashes| {
                try expectSame(comptime stroked(d, attrs ++ "stroke-dasharray='" ++ dashes ++ "'"), comptime stroked(d, attrs));
            }
        }
    }
    // The dash ends just where the path does.
    try expectSame(comptime stroked(square_path, wide ++ "stroke-dasharray='80 10'"), comptime stroked(square_path, wide));
    inline for (.{ "<rect x='10' y='10' width='20' height='20' ", "<polygon points='10,10 30,10 30,30 10,30' " }) |shape| {
        try expectAlphas("<svg width='40' height='40'>" ++ shape ++ wide ++ "stroke='red' stroke-dasharray='100 10'/></svg>", &.{.{ 7, 7, 255 }});
    }
}

test "dashes on both sides of the start of a closed path are one" {
    // On from 0 to 15 and from 75 to 80, with a gap before and after.
    const both = wide ++ "stroke-dasharray='15 10' ";
    try expectAlphas(comptime stroked(square_path, both), &.{
        .{ 6, 6, 255 }, .{ 7, 7, 255 }, .{ 9, 9, 255 }, .{ 24, 8, 255 }, .{ 25, 8, 0 }, .{ 8, 14, 255 }, .{ 8, 15, 0 },
    });
    try expectAlphas("<svg width='40' height='40'><rect x='10' y='10' width='20' height='20' stroke='red' " ++ both ++ "/></svg>", &.{.{ 7, 7, 255 }});
    // It is a join, not two caps.
    try expectAlphas(comptime stroked(square_path, both ++ "stroke-linejoin='bevel'"), &.{ .{ 6, 6, 0 }, .{ 7, 7, 0 }, .{ 9, 9, 255 } });
    try expectAlphas(comptime stroked(square_path, both ++ "stroke-linejoin='bevel' stroke-linecap='square'"), &.{
        .{ 6, 6, 0 }, .{ 9, 9, 255 }, .{ 28, 7, 255 }, .{ 29, 7, 0 }, .{ 7, 18, 255 }, .{ 7, 19, 0 },
    });
    // The last dash ends just at the start.
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-dasharray='20 40'"), &.{ .{ 6, 6, 255 }, .{ 29, 8, 255 }, .{ 30, 8, 0 }, .{ 8, 29, 255 }, .{ 8, 30, 0 } });
    // Offsets that leave the start within a dash.
    try expectAlphas(comptime stroked(square_path, both ++ "stroke-dashoffset='5'"), &.{ .{ 6, 6, 255 }, .{ 19, 8, 255 }, .{ 20, 8, 0 }, .{ 8, 19, 255 }, .{ 8, 20, 0 } });
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-dasharray='10 30' stroke-dashoffset='-75'"), &.{
        .{ 6, 6, 255 }, .{ 14, 8, 255 }, .{ 15, 8, 0 }, .{ 8, 14, 255 }, .{ 8, 15, 0 },
    });
}

test "a gap on either side of the start of a closed path leaves the corner open" {
    // On from 0 to 25, and off from 65.
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-dasharray='25 15'"), &.{ .{ 7, 7, 0 }, .{ 9, 8, 0 }, .{ 10, 8, 255 }, .{ 8, 12, 0 } });
    // Off to 15, and on from 55.
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-dasharray='25 15' stroke-dashoffset='25'"), &.{ .{ 7, 7, 0 }, .{ 8, 9, 0 }, .{ 8, 10, 255 }, .{ 15, 8, 0 } });
    // An open path has two caps where it returns to its start.
    try expectAlphas(comptime stroked("M10 10H30V30H10V10", wide ++ "stroke-dasharray='15 10'"), &.{ .{ 7, 7, 0 }, .{ 10, 8, 255 }, .{ 8, 10, 255 } });
    // A dot at the start stays a dot.
    try expectAlphas(comptime stroked(square_path, wide ++ "stroke-linecap='round' stroke-dasharray='0 20'"), &.{ .{ 6, 6, 0 }, .{ 10, 10, 255 }, .{ 30, 10, 255 }, .{ 20, 10, 0 } });
}

test "each closed subpath joins its own dashes" {
    // Whole, then on at both ends, then open.
    try expectAlphas(comptime stroked("M10 10H20V20H10ZM30 10H50V30H30ZM8 35H28", "fill='none' stroke-width='4' stroke-dasharray='45 5'"), &.{
        .{ 8, 8, 255 }, .{ 21, 21, 255 }, .{ 28, 8, 255 }, .{ 31, 31, 255 }, .{ 45, 31, 255 }, .{ 44, 31, 0 }, .{ 40, 31, 0 }, .{ 39, 31, 255 }, .{ 7, 35, 0 }, .{ 8, 35, 255 },
    });
    // Drawing goes on from the start without another `M`.
    try expectAlphas(comptime stroked("M10 10H20V20H10ZH4", "fill='none' stroke-width='4' stroke-dasharray='15 10'"), &.{ .{ 8, 8, 255 }, .{ 4, 10, 255 }, .{ 3, 10, 0 } });
}

test "limits of dashes on closed paths" {
    // Nine points: two for three of the dashes, and three around a corner.
    const source = comptime stroked(square_path, wide ++ "stroke-dasharray='15 10'");
    try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, source, null, null, .{ .max_total_points = 8 }));
    var fits = try root.renderSvg(gpa, source, null, null, .{ .max_total_points = 9 });
    fits.deinit();
    const fine = comptime stroked(square_path, "fill='none' stroke-dasharray='.005'");
    try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, fine, null, null, .{ .max_total_points = 1000 }));
    try std.testing.expectError(error.RenderWorkLimitExceeded, root.renderSvg(gpa, fine, null, null, .{ .max_raster_work = 20_000 }));

    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var image = try root.renderSvg(allocator, source, null, null, .{});
            image.deinit();
        }
    }.run, .{});
}

test "a dash shorter than coordinates can tell is a dot" {
    const at = "<svg width='88' height='10' viewBox='2040 0 88 10'><path d='M2048 5H2128' stroke='red' stroke-width='8' stroke-dasharray='.0001 20' ";
    try expectAlphas(at ++ "stroke-linecap='round'/></svg>", &.{ .{ 8, 5, 255 }, .{ 5, 5, 255 }, .{ 28, 5, 255 }, .{ 48, 5, 255 }, .{ 18, 5, 0 } });
    try expectAlphas(at ++ "stroke-linecap='square'/></svg>", &.{ .{ 4, 2, 255 }, .{ 11, 7, 255 }, .{ 3, 5, 0 }, .{ 12, 5, 0 }, .{ 25, 2, 255 } });
}

test "a last dash without a segment of its own keeps its cap" {
    // On from 0 to 10, and from 79.9999 to 80, which is no way at these coordinates.
    const at = "<svg width='40' height='40' viewBox='2038 2038 40 40'><path d='M2048 2048h20v20h-20Z' fill='none' stroke='red' stroke-width='8' stroke-dasharray='10 69.9999' ";
    try expectAlphas(at ++ "stroke-linecap='round'/></svg>", &.{ .{ 10, 10, 255 }, .{ 7, 10, 255 }, .{ 7, 8, 255 }, .{ 9, 7, 255 }, .{ 6, 6, 0 }, .{ 22, 10, 255 }, .{ 8, 20, 0 } });
    try expectAlphas(at ++ "stroke-linecap='square'/></svg>", &.{ .{ 7, 7, 255 }, .{ 10, 10, 255 }, .{ 23, 10, 255 }, .{ 24, 10, 0 }, .{ 8, 20, 0 } });
}

test "lines longer than single precision holds" {
    // From one width before the picture, with the dash reaching all of it.
    const across = "<svg width='3e38' height='3e38'><path d='M-3e38 1.5e38H3e38' fill='none' stroke='red' stroke-width='5e37' ";
    for ([_][]const u8{ across ++ "/></svg>", across ++ "stroke-dasharray='200% 200%'/></svg>", across ++ "stroke-linecap='square' stroke-dasharray='300%'/></svg>" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var image = try root.renderSvg(gpa, source, 24, 24, .{});
        defer image.deinit();
        for ([_]u32{ 0, 12, 23 }) |x| {
            try std.testing.expectEqual(@as(u8, 255), image.getPixel(x, 12).a);
            try std.testing.expectEqual(@as(u8, 0), image.getPixel(x, 8).a);
        }
    }
    // A corner between two of them, at (20, 20).
    var corner = try root.renderSvg(gpa, "<svg width='3e38' height='3e38'><path d='M-3e38 2.5e38H2.5e38V-3e38' fill='none' stroke='red' stroke-width='5e37'/></svg>", 24, 24, .{});
    defer corner.deinit();
    for ([_][2]u32{ .{ 0, 20 }, .{ 20, 0 }, .{ 21, 21 } }) |at| try std.testing.expectEqual(@as(u8, 255), corner.getPixel(at[0], at[1]).a);
    try std.testing.expectEqual(@as(u8, 0), corner.getPixel(22, 22).a);
    try std.testing.expectEqual(@as(u8, 0), corner.getPixel(17, 17).a);
}

test "dashes keep their place along a long line" {
    // Dashes 10412 and 10413 begin at 99955.2 and 99964.8.
    try expectAlphas("<svg width='40' height='10' viewBox='99950 0 40 10'><path d='M0 5H100000' stroke='red' stroke-width='4' stroke-dasharray='3.3 6.3'/></svg>", &.{
        .{ 4, 5, 0 },    .{ 6, 5, 255 },  .{ 7, 5, 255 }, .{ 9, 5, 0 },  .{ 13, 5, 0 },
        .{ 15, 5, 255 }, .{ 17, 5, 255 }, .{ 19, 5, 0 },  .{ 23, 5, 0 },
    });
}

test "offsets far from the length of the pattern" {
    inline for (.{
        // Off for ten units, and on from there.
        .{ "1e9 1e9' stroke-dashoffset='-10", 0, 255 },
        .{ "3e38 3e38' stroke-dashoffset='-10", 0, 255 },
        .{ "3e38 3e38 3e38' stroke-dashoffset='-10", 0, 255 },
        .{ "1e9 1e9 1e9' stroke-dashoffset='-10", 0, 255 },
        .{ "1e9 1e9' stroke-dashoffset='1999999990", 0, 255 },
        .{ "1e9 1e9' stroke-dashoffset='-2000000010", 0, 255 },
        // On for ten units, and off from there.
        .{ "1e9 1e9' stroke-dashoffset='999999990", 255, 0 },
        .{ "1e9 1e9' stroke-dashoffset='-3000000010", 255, 0 },
        .{ "10 3e38", 255, 0 },
        // Neither changes in the picture.
        .{ "3e38 3e38' stroke-dashoffset='10", 255, 255 },
        .{ "3e38 3e38' stroke-dashoffset='3e38", 0, 0 },
        .{ "3e38 3e38' stroke-dashoffset='-3e38", 0, 0 },
    }) |case| {
        const before: u8 = case[1];
        const after: u8 = case[2];
        try expectAlphas(comptime stroked("M0 5H40", "stroke-width='4' stroke-dasharray='" ++ case[0] ++ "'"), &.{
            .{ 0, 5, before }, .{ 9, 5, before }, .{ 10, 5, after }, .{ 39, 5, after },
        });
    }
    try expectDashes("10' stroke-dashoffset='100000005", &.{ 0, 4, 15, 24 }, &.{ 5, 14, 25 });
}

test "an offset and one whole pattern more or less are the same" {
    var texts: [3][256]u8 = undefined;
    for ([_][]const u8{ "0 8 5 5", "5 5 0 8", "0 0 9 9", "4 0 5 9", "4 2 3" }) |list| {
        for (0..19) |offset| {
            var sources: [3][]const u8 = undefined;
            for (&sources, &texts, [_]i32{ 0, -1, 2 }) |*source, *text, turns| {
                source.* = try std.fmt.bufPrint(text, "<svg width='60' height='10'><path d='M8 5H50' stroke='red' stroke-width='2' " ++
                    "stroke-linecap='round' stroke-dasharray='{s}' stroke-dashoffset='{d}'/></svg>", .{ list, @as(i32, @intCast(offset)) + turns * 18 });
            }
            try expectSame(sources[0], sources[1]);
            try expectSame(sources[0], sources[2]);
        }
    }
}

test "dash percentages that only fit into double precision" {
    // The percentages refer to 3e38. Off for half of the picture.
    var image = try root.renderSvg(gpa, "<svg width='3e38' height='3e38'><path d='M0 1.5e38H3e38' stroke='red' stroke-width='5e37' " ++
        "stroke-dasharray='200% 200%' stroke-dashoffset='-50%'/></svg>", 24, 24, .{});
    defer image.deinit();
    for ([_]u32{ 0, 5, 11 }) |x| try std.testing.expectEqual(@as(u8, 0), image.getPixel(x, 12).a);
    for ([_]u32{ 12, 18, 23 }) |x| try std.testing.expectEqual(@as(u8, 255), image.getPixel(x, 12).a);
}

test "one bad dash length spoils the list" {
    inline for (.{ "5px,-3px", "-1", "5,wide", "5 3q", "5,,3", "5,", "", "5 1e99", "5-3", "1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 -1" }) |list| {
        try expectDashes(list, &.{ 0, 5, 6, 7, 13, 30, 59 }, &.{});
        // The inherited list stands.
        try expectAlphas("<svg width='60' height='10'><g stroke-dasharray='10'><path d='M0 5H60' stroke='red' stroke-width='4' stroke-dasharray='" ++
            list ++ "'/></g></svg>", &.{ .{ 5, 5, 255 }, .{ 15, 5, 0 }, .{ 25, 5, 255 } });
    }
}

test "dashes are work before they are made" {
    // Ten thousand dashes and gaps that leave nothing to fill.
    const unseen = "<svg width='8' height='8'><path d='M0 5H100' stroke='red' stroke-dasharray='0 .01'/></svg>";
    try std.testing.expectError(error.RenderWorkLimitExceeded, root.renderSvg(gpa, unseen, null, null, .{ .max_raster_work = 100_000 }));
    var fits = try root.renderSvg(gpa, unseen, null, null, .{ .max_raster_work = 200_000 });
    fits.deinit();

    // A budget for a hundred polygons allocates no more than those.
    const dots = "<svg width='8' height='8'><path d='M0 5H100' stroke='red' stroke-linecap='square' stroke-dasharray='0 .01'/></svg>";
    var counting: std.testing.FailingAllocator = .init(gpa, .{});
    try std.testing.expectError(error.RenderWorkLimitExceeded, root.renderSvg(counting.allocator(), dots, null, null, .{ .max_raster_work = 2_500 }));
    try std.testing.expect(counting.allocated_bytes < 64 * 1024);
}

test "the outline of a stroke is bounded" {
    // Three segments with four corners each, and two discs with 256.
    const source = "<svg width='8' height='8'><path d='M0 0H9V9H0' fill='none' stroke='red' stroke-width='9000' stroke-linejoin='round'/></svg>";
    try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, source, null, null, .{ .max_total_points = 4 }));
    var fits = try root.renderSvg(gpa, source, null, null, .{ .max_total_points = 9 });
    fits.deinit();
}

/// Whether a picture of `size` pixels shows the disc that touches its sides.
fn expectDisc(source: []const u8, size: u32) !void {
    errdefer std.debug.print("{s}\n", .{source});
    var image = try root.renderSvg(gpa, source, size, size, .{});
    defer image.deinit();
    const r = @as(f64, @floatFromInt(size)) / 2.0;
    for (0..size) |y| for (0..size) |x| {
        const dx = @as(f64, @floatFromInt(x)) + 0.5 - r;
        const dy = @as(f64, @floatFromInt(y)) + 0.5 - r;
        const distance = @sqrt(dx * dx + dy * dy);
        const alpha = image.getPixel(@intCast(x), @intCast(y)).a;
        errdefer std.debug.print("alpha {d} at ({d}, {d})\n", .{ alpha, x, y });
        // Half a pixel's diagonal, and a tenth of a pixel for the polygon.
        if (distance < r - 0.81) try std.testing.expectEqual(@as(u8, 255), alpha);
        if (distance > r + 0.81) try std.testing.expectEqual(@as(u8, 0), alpha);
    };
}

test "curves are smooth at the size they are drawn" {
    for ([_][]const u8{
        "<svg viewBox='0 0 1 1'><circle cx='.5' cy='.5' r='.5'/></svg>",
        "<svg viewBox='0 0 1 1'><rect width='1' height='1' rx='.5'/></svg>",
        "<svg viewBox='0 0 1 1'><path d='M0 .5A.5 .5 0 0 1 1 .5A.5 .5 0 0 1 0 .5'/></svg>",
        "<svg viewBox='0 0 1 1'><path d='M0 .5C0 .22386.22386 0 .5 0S1 .22386 1 .5.77614 1 .5 1 0 .77614 0 .5'/></svg>",
        // Transforms count as well as the viewBox.
        "<svg viewBox='0 0 8 8'><g transform='scale(2)'><g transform='rotate(30 2 2) scale(4)'><circle cx='.5' cy='.5' r='.5'/></g></g></svg>",
        "<svg viewBox='0 0 1 1'><path d='M.5 .5h0' stroke='red' stroke-linecap='round'/></svg>",
        "<svg viewBox='0 0 .001 .001'><circle cx='.0005' cy='.0005' r='.0005'/></svg>",
        "<svg viewBox='0 0 1 1'><clipPath id='c'><circle cx='.5' cy='.5' r='.5'/></clipPath><rect width='1' height='1' clip-path='url(#c)'/></svg>",
    }) |source| {
        try expectDisc(source, 512);
        try expectDisc(source, 48);
    }
}

test "round joins are smooth at the size they are drawn" {
    var image = try root.renderSvg(gpa, "<svg viewBox='0 0 1 1'><path d='M.5 1V.5H1' fill='none' stroke='red' stroke-width='.5' stroke-linejoin='round'/></svg>", 512, 512, .{});
    defer image.deinit();
    for (0..256) |y| for (0..256) |x| {
        const dx = 255.5 - @as(f64, @floatFromInt(x));
        const dy = 255.5 - @as(f64, @floatFromInt(y));
        const distance = @sqrt(dx * dx + dy * dy);
        const alpha = image.getPixel(@intCast(x), @intCast(y)).a;
        if (distance < 128 - 0.81) try std.testing.expectEqual(@as(u8, 255), alpha);
        if (distance > 128 + 0.81) try std.testing.expectEqual(@as(u8, 0), alpha);
    };
}

test "the number of lines in a curve is bounded at every scale" {
    for ([_]f32{ 0, -1, 1e-30, 1e30, std.math.floatMax(f32), std.math.inf(f32), std.math.nan(f32) }) |scale| {
        const curves = try path.parsePathData(gpa, "M0 0C0 9 9 9 9 0Q4 4 0 0", .{ .scale = scale });
        defer path.freeSubpaths(gpa, curves);
        try std.testing.expect(curves[0].points.len <= 1 + 2 * 64);
        const arc = try path.parsePathData(gpa, "M0 0A5 5 0 1 1 1 1", .{ .scale = scale });
        defer path.freeSubpaths(gpa, arc);
        try std.testing.expect(arc[0].points.len <= 1 + 4 * 64);
        const ellipse = try path.buildEllipse(gpa, 0, 0, 9, 5, .{ .scale = scale });
        defer path.freeSubpaths(gpa, ellipse);
        try std.testing.expect(ellipse[0].points.len >= 16 and ellipse[0].points.len <= 4 * 64);
    }
}

test "enlarging a picture does not run it out of points" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    // 1500 curves need at most 17 lines each at their own size, and 64 at this one.
    try text.appendSlice(gpa, "<svg width='8' height='8'><path transform='scale(1e30)' d='M0 0");
    for (0..1500) |_| try text.appendSlice(gpa, "Q9 9 0 0");
    try text.appendSlice(gpa, "'/></svg>");
    var image = try root.renderSvg(gpa, text.items, null, null, .{});
    image.deinit();
}

test "running out of points drops no corner" {
    // Five pixels wide.
    const source = "<svg width='8' height='8'><path transform='scale(100000)' d='M0 0L.00005 0L.00005 .00005Z'/></svg>";
    try std.testing.expectError(error.PointLimitExceeded, root.renderSvg(gpa, source, null, null, .{ .max_total_points = 2 }));
    var image = try root.renderSvg(gpa, source, null, null, .{ .max_total_points = 3 });
    defer image.deinit();
    try std.testing.expectEqual(@as(u8, 255), image.getPixel(3, 1).a);
    try std.testing.expectEqual(@as(u8, 0), image.getPixel(1, 3).a);
}

test "the largest scale of a matrix" {
    const cases = .{
        .{ "rotate(30) scale(3 2)", 3.0 },
        .{ "scale(-5 2) rotate(77)", 5.0 },
        .{ "matrix(1 0 1 1 90 90)", 1.618034 },
        .{ "scale(0)", 0.0 },
        .{ "scale(1e30)", 1e30 },
    };
    inline for (cases) |case| {
        try std.testing.expectApproxEqRel(@as(f32, case[1]), Matrix.parseList(case[0]).largestScale(), 1e-5);
    }
}
