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

test "pixel hashes shared with the ported package" {
    try expectHashes(&fixtures.unchanged);
}

test "pixel hashes of fixed behaviour" {
    try expectHashes(&fixtures.fixed);
}
