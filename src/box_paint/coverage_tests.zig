//! Radii, distances, and the exact coverage of boxes, paths and rings.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const box_sdf = @import("box_sdf.zig");
const box_ring = @import("box_ring.zig");
const aa_edge = @import("aa_edge.zig");
const aa_path = @import("aa_path.zig");
const shape_mask = @import("shape_mask.zig");
const cases = @import("test_cases.zig");

const testing = std.testing;
const Rect = geometry.Rect;
const Radii = corner_radii.ResolvedCornerRadii;
const Spec = corner_radii.CornerRadiiSpec;
const Point = aa_edge.Point;
const inf = std.math.inf(f32);
const nan = std.math.nan(f32);
const huge = std.math.floatMax(f32);

pub fn radiiOf(v: [8]f32) Radii {
    return .{ .tl_x = v[0], .tl_y = v[1], .tr_x = v[2], .tr_y = v[3], .br_x = v[4], .br_y = v[5], .bl_x = v[6], .bl_y = v[7] };
}

fn expectRadii(expected: [8]f32, actual: Radii) !void {
    const want = radiiOf(expected);
    errdefer std.debug.print("{any}\n", .{actual});
    inline for (@typeInfo(Radii).@"struct".field_names) |name| {
        try testing.expectApproxEqAbs(@field(want, name), @field(actual, name), 0.001);
    }
}

test "radii that overlap are all scaled by the same" {
    // CSS Backgrounds 3, section 5.5.
    const clamped = Spec.uniformPx(9999.0).resolve(80.0, 40.0);
    try testing.expectApproxEqAbs(20.0, clamped.tl_x, 0.01);
    try testing.expectApproxEqAbs(20.0, clamped.tl_y, 0.01);
    try testing.expectApproxEqAbs(20.0, clamped.br_x, 0.01);

    var spec: Spec = .uniformPx(12);
    spec.tl = .{ .x = .{ .value = 60 }, .y = .{ .value = 6 } };
    spec.tr = .{ .x = .{ .value = 60 }, .y = .{ .value = 30 } };
    // The top is 120 for a side of 100.
    try expectRadii(.{ 50, 5, 50, 25, 10, 10, 10, 10 }, spec.resolve(100, 200));
    // The right side is 42 for a side of 21, which is tighter.
    try expectRadii(.{ 30, 3, 30, 15, 6, 6, 6, 6 }, spec.resolve(100, 21));
    // Radii that just fit stay as they are.
    try expectRadii(.{ 60, 6, 60, 30, 12, 12, 12, 12 }, spec.resolve(120, 42));
}

test "percentages of radii refer to their own axis" {
    var spec: Spec = .{};
    spec.br = .{ .x = .{ .value = 25, .is_percent = true }, .y = .{ .value = 10, .is_percent = true } };
    try expectRadii(.{ 0, 0, 0, 0, 20, 4, 0, 0 }, spec.resolve(80, 40));
    // A corner with only one radius is sharp.
    spec.br.y.value = 0;
    try testing.expect(spec.isZero());
    try testing.expect(spec.resolve(80, 40).isZero());
}

test "radii without sense are sharp corners, and huge ones are round" {
    for ([_]f32{ nan, inf, -inf, -3, 0 }) |v| {
        try testing.expect(Spec.uniformPx(v).isZero());
        const spec: Spec = .{ .tl = .{ .x = .{ .value = v }, .y = .{ .value = 5 } } };
        try testing.expect(spec.resolve(50, 50).isZero());
        try testing.expect(Spec.uniformPx(5).resolve(v, 50).isZero());
    }
    // Their sums are larger than any number.
    for ([_]f32{ 1e18, 1e30, huge }) |v| try expectRadii(@splat(20), Spec.uniformPx(v).resolve(80, 40));
    var wild = radiiOf(.{ nan, 5, 5, inf, 7, 7, -1, 7 });
    wild.clampToBox(100, 100);
    try expectRadii(.{ 0, 0, 0, 100, 7e-17, 7e-17, 0, 0 }, wild);
}

test "the inner side of a border is less round by its widths" {
    const outer = radiiOf(.{ 20, 10, 20, 10, 20, 10, 3, 3 });
    // Top 4, right 5, bottom 6, left 7.
    try expectRadii(.{ 13, 6, 15, 6, 15, 4, 0, 0 }, outer.insetEdges(4, 5, 6, 7, 88, 90));
    // One axis without a rest makes the corner sharp.
    try expectRadii(@splat(0), outer.insetEdges(10, 1, 10, 1, 98, 80));
    try expectRadii(.{ 18, 8, 18, 8, 18, 8, 1, 1 }, outer.insetBy(2, 96, 96));
}

test "the corners of a shadow with spread" {
    // At least as round as the spread: the same circle around it.
    try expectRadii(@splat(25), Radii.uniform(20, 100, 100).outsetFor(100, 100, 5));
    // Sharp corners stay sharp, and small ones become only a little rounder:
    // 2 + 10 * (1 - 0.8^3 * (1 - 0.04^3)).
    try expectRadii(.{ 0, 0, 6.8803, 6.8803, 0, 0, 0, 0 }, radiiOf(.{ 0, 0, 2, 2, 0, 0, 0, 0 }).outsetFor(100, 100, 10));
    try expectRadii(@splat(12), Radii.uniform(20, 100, 100).outsetFor(100, 100, -8));
    try expectRadii(@splat(0), Radii.uniform(6, 100, 100).outsetFor(100, 100, -8));
    try expectRadii(.{ 0, 0, 7, 7, 0, 0, 0, 0 }, radiiOf(.{ 0, 0, 2, 2, 0, 0, 0, 0 }).adjustForSpread(5, 110, 110));
}

test "distances to boxes" {
    const box: Rect = .{ .x = 10, .y = 20, .w = 100, .h = 60 };
    try testing.expectEqual(-30, box_sdf.rectSdf(60, 50, box));
    try testing.expectEqual(0, box_sdf.rectSdf(10, 50, box));
    try testing.expectEqual(7, box_sdf.rectSdf(117, 50, box));

    const round = Radii.uniform(20, 100, 60);
    try testing.expectEqual(-30, box_sdf.roundedRectSdf(60, 50, box, round));
    try testing.expectEqual(0, box_sdf.roundedRectSdf(60, 20, box, round));
    try testing.expectEqual(5, box_sdf.roundedRectSdf(60, 85, box, round));
    const diagonal = 20.0 * @sqrt(2.0) - 20.0;
    for ([_][2]f32{ .{ 10, 20 }, .{ 110, 20 }, .{ 110, 80 }, .{ 10, 80 } }) |corner| {
        try testing.expectApproxEqAbs(diagonal, box_sdf.roundedRectSdf(corner[0], corner[1], box, round), 1e-4);
    }
    // A corner without a radius is as sharp as it was.
    var one = round;
    one.tl_x = 0;
    one.tl_y = 0;
    try testing.expectEqual(0, box_sdf.roundedRectSdf(10, 20, box, one));
}

test "a point near two opposite corners is outside if it is outside of either" {
    // Two circles of radius 4000 whose centres are the other two corners of the box.
    const box: Rect = .{ .x = -3990, .y = -3990, .w = 4000, .h = 4000 };
    for ([_]Radii{ radiiOf(.{ 4000, 4000, 0, 0, 4000, 4000, 0, 0 }), radiiOf(.{ 0, 0, 4000, 4000, 0, 0, 4000, 4000 }) }, 0..) |radii, i| {
        for ([_][2]f64{ .{ 0.5, 0.5 }, .{ -3980, -3980 }, .{ -2000, -2000 }, .{ -1165, -1165 }, .{ -1155, -1155 }, .{ -3000, -500 } }) |p| {
            const x = p[0];
            const y = p[1];
            const near = std.math.hypot(x - 10, y - 10) - 4000;
            const far = std.math.hypot(x + 3990, y + 3990) - 4000;
            // The second box is the first one from the other side.
            const px: f32 = @floatCast(if (i == 0) x else -3980 - x);
            errdefer std.debug.print("{d},{d}\n", .{ px, y });
            try testing.expectApproxEqAbs(@as(f32, @floatCast(@max(near, far))), box_sdf.roundedRectSdf(px, @floatCast(y), box, radii), 0.01);
        }
    }
    // Beside a corner that is as large as the box the other sides still end.
    const one = radiiOf(.{ 4000, 4000, 0, 0, 0, 0, 0, 0 });
    try testing.expectApproxEqAbs(-0.25, box_sdf.roundedRectSdf(9.75, -2000, box, one), 1e-3);
    try testing.expectApproxEqAbs(-0.25, box_sdf.roundedRectSdf(-2000, 9.75, box, one), 1e-3);
}

test "distances to elliptical corners are right near the curve, however round" {
    for ([_][2]f32{ .{ 40, 20 }, .{ 20, 40 }, .{ 300, 7 }, .{ 9e5, 5e5 }, .{ 4e6, 3e6 }, .{ 2e7, 5e6 } }) |r| {
        const rx, const ry = r;
        const box: Rect = .{ .x = 0, .y = 0, .w = 3 * rx, .h = 3 * ry };
        const radii = radiiOf(.{ rx, ry, 0, 0, 0, 0, 0, 0 });
        // Points of the curve by a 3-4-5 triangle.
        const x = rx * (1.0 - 0.6);
        const y = ry * (1.0 - 0.8);
        const near = @max(0.01, 1e-6 * @max(rx, ry));
        errdefer std.debug.print("{d} by {d}\n", .{ rx, ry });
        try testing.expectApproxEqAbs(0.0, box_sdf.roundedRectSdf(x, y, box, radii), near);
        const nx = -0.6 / rx / std.math.hypot(0.6 / rx, 0.8 / ry);
        const ny = -0.8 / ry / std.math.hypot(0.6 / rx, 0.8 / ry);
        const step = @max(0.5, 1e-5 * @max(rx, ry));
        for ([_]f32{ -step, step }) |by| {
            const d = box_sdf.roundedRectSdf(x + nx * by, y + ny * by, box, radii);
            try testing.expectApproxEqAbs(by, d, @max(near, @abs(by) * 0.15));
        }
    }
}

test "shapes that overlap are filled once and a hole stays open" {
    var path: aa_path.Path = .{};
    defer path.deinit(testing.allocator);
    const Box = struct { x0: f32, y0: f32, x1: f32, y1: f32, back: bool = false };
    // Two boxes across each other, and one inside that winds the other way.
    for ([_]Box{
        .{ .x0 = 0, .y0 = 1, .x1 = 6, .y1 = 3 },
        .{ .x0 = 1, .y0 = 0, .x1 = 2.5, .y1 = 4 },
        .{ .x0 = 4, .y0 = 1.5, .x1 = 5, .y1 = 2.5, .back = true },
    }) |b| {
        try addPolygon(&path, &.{
            .{ .x = b.x0, .y = b.y0 },
            if (b.back) .{ .x = b.x0, .y = b.y1 } else .{ .x = b.x1, .y = b.y0 },
            .{ .x = b.x1, .y = b.y1 },
            if (b.back) .{ .x = b.x1, .y = b.y0 } else .{ .x = b.x0, .y = b.y1 },
        });
    }
    const area = path.bounds().?;
    var pixels: [6 * 4]u8 = undefined;
    try testing.expectEqual(pixels.len, area.width() * area.height());
    try aa_path.fill(testing.allocator, path, area, &pixels);
    const expected = [_][6]u8{
        .{ 0, 255, 128, 0, 0, 0 },
        .{ 255, 255, 255, 255, 128, 255 },
        .{ 255, 255, 255, 255, 128, 255 },
        .{ 0, 255, 128, 0, 0, 0 },
    };
    for (expected, 0..) |row, y| for (row, pixels[y * 6 ..][0..6], 0..) |want, got, x| {
        errdefer std.debug.print("{d},{d}: {d} instead of {d}\n", .{ x, y, got, want });
        try testing.expect(@abs(@as(i32, want) - got) <= 2);
    };
}

test "pixels in twos under a slanted edge are marked if the shape is not convex" {
    const edge = [_]Point{ .{ .x = 0.5, .y = 0 }, .{ .x = 40, .y = 0 }, .{ .x = 40, .y = 4 }, .{ .x = 4.5, .y = 4 } };
    for ([_]bool{ true, false }) |second_box| {
        var path: aa_path.Path = .{};
        defer path.deinit(testing.allocator);
        const more = [_]Point{ .{ .x = 50, .y = 0 }, .{ .x = 60, .y = 0 }, .{ .x = 60, .y = 4 }, .{ .x = 50, .y = 4 } };
        for ([_][4]Point{ edge, more }, 0..) |points, i| {
            if (i == 1 and !second_box) break;
            try addPolygon(&path, &points);
        }
        const area: aa_path.Bounds = .{ .x0 = 0, .y0 = 0, .x1 = 60, .y1 = 4 };
        var pixels: [60 * 4]u8 = undefined;
        var pairs: [60 * 4]bool = undefined;
        try aa_path.fillMarking(testing.allocator, path, area, &pixels, &pairs);
        for (pairs, 0..) |marked, i| {
            const x = i % 60;
            const y = i / 60;
            errdefer std.debug.print("{d},{d}\n", .{ x, y });
            try testing.expectEqual(second_box and (x == y or x == y + 1), marked);
        }
        var plain: [60 * 4]u8 = undefined;
        try aa_path.fill(testing.allocator, path, area, &plain);
        try testing.expectEqualSlices(u8, &plain, &pixels);
    }
}

fn addPolygon(path: *aa_path.Path, points: []const Point) !void {
    try path.moveTo(testing.allocator, points[0]);
    for (points[1..]) |p| try path.lineTo(testing.allocator, p);
    try path.lineTo(testing.allocator, points[0]);
}

test "a path that starts above the area, or at its top, has the same coverage in it" {
    const width = 70;
    const height = 90;
    var path: aa_path.Path = .{};
    defer path.deinit(testing.allocator);
    // A box with a round hole; the curves of the hole end at different heights.
    try addPolygon(&path, &.{ .{ .x = 0, .y = 0 }, .{ .x = width, .y = 0 }, .{ .x = width, .y = height }, .{ .x = 0, .y = height } });
    const left = 10;
    const right = 60;
    const top = 12;
    const bottom = 80;
    const start: Point = .{ .x = 35, .y = top };
    try path.moveTo(testing.allocator, start);
    try path.quadTo(testing.allocator, .{ .x = left + 6, .y = top }, .{ .x = left + 4, .y = 25 });
    try path.quadTo(testing.allocator, .{ .x = left, .y = 34 }, .{ .x = left, .y = 46 });
    try path.quadTo(testing.allocator, .{ .x = left, .y = bottom }, .{ .x = 35, .y = bottom });
    try path.quadTo(testing.allocator, .{ .x = right, .y = bottom }, .{ .x = right, .y = 46 });
    try path.quadTo(testing.allocator, .{ .x = right, .y = 34 }, .{ .x = right - 4, .y = 25 });
    try path.quadTo(testing.allocator, .{ .x = right - 6, .y = top }, start);

    var whole: [width * height]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = width, .y1 = height }, &whole);
    try testing.expectEqual(0, whole[46 * width + 35]);
    try testing.expectEqual(255, whole[46 * width + 5]);
    for (1..height) |y0| {
        var part: [width * height]u8 = undefined;
        const pixels = part[0 .. width * (height - y0)];
        try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = @intCast(y0), .x1 = width, .y1 = height }, pixels);
        for (whole[width * y0 ..], pixels, 0..) |want, got, i| {
            errdefer std.debug.print("from {d}: {d},{d} is {d} instead of {d}\n", .{ y0, i % width, y0 + i / width, got, want });
            // The rows between the pixel rows are not the same everywhere.
            try testing.expect(@abs(@as(i32, want) - got) <= 9);
        }
    }
}

fn ringOf(rect: Rect, radii: Radii, widths: geometry.BorderWidths, clip: geometry.IntClip) !@import("folded_mask.zig").Mask {
    var outer = radii;
    outer.clampToBox(rect.w, rect.h);
    const inner = rect.inset(widths);
    const inner_radii = outer.insetEdges(widths.top, widths.right, widths.bottom, widths.left, inner.w, inner.h);
    return (try box_ring.coverage(testing.allocator, rect, outer, widths, inner, inner_radii, clip)).?;
}

test "rings have the coverage of the package they come from" {
    for (cases.rings, 0..) |c, i| {
        const w = c.widths;
        var mask = try ringOf(
            .{ .x = c.rect[0], .y = c.rect[1], .w = c.rect[2], .h = c.rect[3] },
            radiiOf(c.radii),
            .{ .top = w[0], .right = w[1], .bottom = w[2], .left = w[3] },
            .{ .x0 = 0, .y0 = 0, .x1 = 400, .y1 = 400 },
        );
        defer mask.deinit(testing.allocator);
        errdefer std.debug.print("ring {d}\n", .{i});
        try testing.expectEqual(c.hash, cases.hash(mask.alphas) ^ cases.hash(std.mem.sliceAsBytes(mask.pairs)));
    }
}

test "a ring with uneven widths and elliptical corners covers what lies between two boxes" {
    const rect: Rect = .{ .x = 5, .y = 3, .w = 120, .h = 90 };
    const radii = radiiOf(.{ 30, 12, 8, 40, 25, 25, 50, 9 });
    const widths: geometry.BorderWidths = .{ .top = 1, .right = 7, .bottom = 12, .left = 3 };
    const clip: geometry.IntClip = .{ .x0 = 0, .y0 = 0, .x1 = 130, .y1 = 100 };
    var mask = try ringOf(rect, radii, widths, clip);
    defer mask.deinit(testing.allocator);

    var sum: f64 = 0;
    var y = mask.visible.y0;
    while (y < mask.visible.y1) : (y += 1) {
        var x = mask.visible.x0;
        while (x < mask.visible.x1) : (x += 1) sum += @floatFromInt(mask.at(x, y).alpha);
    }
    const inner = rect.inset(widths);
    const area = roundArea(rect, radii) - roundArea(inner, radii.insetEdges(1, 7, 12, 3, inner.w, inner.h));
    try testing.expectApproxEqRel(area, sum / 255.0, 0.008);

    // Straight parts are as wide as their side.
    for ([_]struct { [2]i32, u8 }{
        .{ .{ 70, 3 }, 255 },   .{ .{ 70, 4 }, 0 },   .{ .{ 70, 80 }, 0 },  .{ .{ 70, 81 }, 255 }, .{ .{ 70, 92 }, 255 },
        .{ .{ 5, 50 }, 255 },   .{ .{ 7, 50 }, 255 }, .{ .{ 8, 50 }, 0 },   .{ .{ 117, 50 }, 0 },  .{ .{ 118, 50 }, 255 },
        .{ .{ 124, 50 }, 255 }, .{ .{ 5, 3 }, 0 },    .{ .{ 124, 92 }, 0 },
    }) |p| {
        errdefer std.debug.print("{any}\n", .{p[0]});
        try testing.expectEqual(p[1], mask.at(p[0][0], p[0][1]).alpha);
    }
}

fn roundArea(r: Rect, radii: Radii) f64 {
    const corners = radii.tl_x * radii.tl_y + radii.tr_x * radii.tr_y + radii.br_x * radii.br_y + radii.bl_x * radii.bl_y;
    return r.w * r.h - (1.0 - std.math.pi / 4.0) * corners;
}

test "a box covers its area, and its distances agree with its coverage" {
    const rect: Rect = .{ .x = 4, .y = 2, .w = 90, .h = 70 };
    const radii = radiiOf(.{ 30, 12, 20, 20, 45, 40, 10, 25 });
    var exact: shape_mask.Outline = try .init(testing.allocator, rect, radii, 0, 80);
    defer exact.deinit(testing.allocator);
    const by_distance: shape_mask.Outline = .{ .rect = rect, .radii = radii, .mask = null };
    try testing.expect(exact.mask != null);
    var sum: f64 = 0;
    var far: usize = 0;
    for (0..80) |row| {
        const y: i32 = @intCast(row);
        const r = exact.row(y);
        for (0..100) |column| {
            const x: i32 = @intCast(column);
            const a: i32 = exact.at(r, x, y);
            const b: i32 = by_distance.at(null, x, y);
            sum += @floatFromInt(a);
            errdefer std.debug.print("{d},{d}: {d} and {d}\n", .{ x, y, a, b });
            // Skia is less exact where a curve is nearly upright.
            try testing.expect(@abs(a - b) <= 80);
            if (@abs(a - b) > 32) far += 1;
        }
    }
    errdefer std.debug.print("{d} pixels\n", .{far});
    try testing.expect(far <= 48);
    try testing.expectApproxEqRel(roundArea(rect, radii), sum / 255.0, 0.008);
}
