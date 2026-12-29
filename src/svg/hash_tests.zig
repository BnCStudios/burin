//! The pixels of whole documents, bit for bit. They hold in every optimization
//! mode and on every target: the arithmetic is IEEE and no libm is involved.

const std = @import("std");
const root = @import("root.zig");
const fixtures = @import("fixtures.zig");

const gpa = std.testing.allocator;

fn expectHashes(list: []const fixtures.Fixture) !void {
    var failed = false;
    for (list) |fixture| {
        var image = try root.renderSvg(gpa, fixture.source, null, null, .{});
        defer image.deinit();
        const actual = fixtures.digest(image.width, image.height, image.pixels);
        if (!std.mem.eql(u8, fixture.sha256, &actual)) {
            std.debug.print("{s}: {s}\n", .{ fixture.name, actual });
            failed = true;
        }
    }
    try std.testing.expect(!failed);
}

fn sourceOf(name: []const u8) []const u8 {
    for (fixtures.fixed) |fixture| if (std.mem.eql(u8, fixture.name, name)) return fixture.source;
    unreachable;
}

test "pixel hashes shared with the ported package" {
    try expectHashes(&fixtures.unchanged);
}

test "colors in the fixture of clips and reuse" {
    var image = try root.renderSvg(gpa, sourceOf("clips-and-reuse"), null, null, .{});
    defer image.deinit();
    // Two pixels to a unit. The tiles are crimson, and #0008 lies over a part.
    const Case = struct { u32, u32, [3]u8 };
    for ([_]Case{
        .{ 8, 10, .{ 220, 20, 60 } },
        .{ 32, 16, .{ 220, 20, 60 } },
        .{ 15, 17, .{ 103, 9, 28 } },
        // Half of the blue tile over #eee, and half of it below half of black.
        .{ 36, 35, .{ 119, 119, 247 } },
        .{ 41, 36, .{ 119, 119, 179 } },
    }) |case| {
        const c = image.getPixel(case[0], case[1]);
        errdefer std.debug.print("({d}, {d}) is {any}\n", .{ case[0], case[1], c });
        try std.testing.expectEqual(@as(u8, 255), c.a);
        for ([_]u8{ c.r, c.g, c.b }, case[2]) |got, want| try std.testing.expect(@max(got, want) - @min(got, want) <= 1);
    }
}

test "colors in the fixture of gradients" {
    var image = try root.renderSvg(gpa, sourceOf("gradients"), null, null, .{});
    defer image.deinit();
    // The first square, up to the stroke of the last one. Along its diagonal, the
    // offset of a pixel is in eightieths, with lime at 32 of them.
    for (0..37) |y| for (0..37) |x| {
        const at: f64 = @floatFromInt(x + y + 1);
        const lime = 255.0 * if (at < 32.0) at / 32.0 else (80.0 - at) / 48.0;
        const expected: [3]f64 = if (at < 32.0) .{ 255.0 - lime, lime, 0.0 } else .{ 0.0, lime, 255.0 - lime };
        const c = image.getPixel(@intCast(x), @intCast(y));
        errdefer std.debug.print("({d}, {d}) is {any}\n", .{ x, y, c });
        for ([_]u8{ c.r, c.g, c.b }, expected) |got, want| {
            try std.testing.expectApproxEqAbs(want, @as(f64, @floatFromInt(got)), 0.5 + 1e-4);
        }
        // Halfway from red to lime, 127.5 rounds up.
        if (x + y + 1 == 16) try std.testing.expectEqual(@as(u8, 128), c.g);
    };
}

test "pixel hashes of fixed behaviour" {
    try expectHashes(&fixtures.fixed);
}
