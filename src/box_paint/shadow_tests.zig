//! Blurred coverage of shadows.

const std = @import("std");
const geometry = @import("geometry.zig");
const corner_radii = @import("corner_radii.zig");
const blur_mask = @import("blur_mask.zig");
const box_ring = @import("box_ring.zig");
const shadow_mask = @import("shadow_mask.zig");
const radiiOf = @import("coverage_tests.zig").radiiOf;
const cases = @import("test_cases.zig");

const testing = std.testing;
const Rect = geometry.Rect;
const IntClip = geometry.IntClip;
const Radii = corner_radii.ResolvedCornerRadii;
const Mask = @import("folded_mask.zig").Mask;
const nan = std.math.nan(f32);
const inf = std.math.inf(f32);

fn clipOf(width: i32, height: i32) IntClip {
    return .{ .x0 = 0, .y0 = 0, .x1 = width, .y1 = height };
}

/// Nothing where the mask has nothing.
fn alphaAt(mask: *const Mask, x: i32, y: i32) i32 {
    const v = mask.visible;
    return if (x < v.x0 or x >= v.x1 or y < v.y0 or y >= v.y1) 0 else mask.at(x, y).alpha;
}

test "blurred shapes have the coverage of the package they come from" {
    const clip = clipOf(160, 140);
    for (cases.blurred, 0..) |c, i| {
        const rect: Rect = .{ .x = c.rect[0], .y = c.rect[1], .w = c.rect[2], .h = c.rect[3] };
        var mask = (if (c.hole) |h|
            try shadow_mask.around(testing.allocator, rect, .{ .x = h[0], .y = h[1], .w = h[2], .h = h[3] }, radiiOf(c.radii), c.sigma, clip, clip)
        else
            try shadow_mask.ofBox(testing.allocator, rect, radiiOf(c.radii), c.sigma, clip)).?;
        defer mask.deinit(testing.allocator);
        errdefer std.debug.print("shape {d}\n", .{i});
        try testing.expectEqual(c.hash, cases.hash(mask.alphas));
    }
}

test "a blur keeps the mass, is even on all sides, and ends at its border" {
    const size = 121;
    for ([_]f32{ 0.4, 0.8, 1, 1.5, 1.99, 2, 2.5, 3, 4.25, 7, 11 }) |sigma| {
        errdefer std.debug.print("sigma {d}\n", .{sigma});
        var mask: [size * size]u8 = @splat(0);
        const from = 50;
        const to = size - from;
        for (from..to) |y| @memset(mask[y * size + from .. y * size + to], 255);
        const blur: blur_mask.Blur = .init(sigma);
        try blur.apply(testing.allocator, &mask, size, size);
        const reach = blur.border();
        try testing.expect(reach < from and @as(f32, @floatFromInt(reach)) >= 2 * sigma - 1);
        var sum: f64 = 0;
        for (0..size) |y| for (0..size) |x| {
            const v = mask[y * size + x];
            sum += @floatFromInt(v);
            errdefer std.debug.print("{d},{d}: {d}\n", .{ x, y, v });
            if (x + reach < from or y + reach < from or x >= to + reach or y >= to + reach) try testing.expectEqual(0, v);
            const other = [_]u8{ mask[y * size + size - 1 - x], mask[(size - 1 - y) * size + x], mask[x * size + y] };
            // The two directions are rounded one after the other.
            for (other) |w| try testing.expect(@abs(@as(i32, v) - w) <= 1);
        };
        const full: f64 = 255 * (to - from) * (to - from);
        try testing.expectApproxEqRel(full, sum, 0.02);
        // The border is no larger than it must be; far away it rounds to nothing.
        if (reach > 0 and sigma < 5) try testing.expect(mask[size / 2 * size + from + 1 - reach] > 0);
    }
}

test "large blurs are three boxes in a row" {
    // As wide as the filter effects specification has them.
    for ([_]struct { f32, usize }{ .{ 2, 4 }, .{ 2.5, 5 }, .{ 3, 6 }, .{ 5, 9 }, .{ 10, 19 }, .{ 16, 30 } }) |c| {
        const sigma, const window = c;
        errdefer std.debug.print("sigma {d}\n", .{sigma});
        const size = 200;
        var expected: [size]f64 = @splat(0);
        // One box is moved half a pixel to the left, one to the right, and the
        // third one is a pixel longer, if there is no middle pixel.
        @memset(expected[90..110], 255);
        const even = window % 2 == 0;
        for ([_][2]usize{
            .{ window / 2, (window - 1) / 2 },
            .{ (window - 1) / 2, window / 2 },
            .{ window / 2, window / 2 },
        }) |reach| {
            var next: [size]f64 = @splat(0);
            for (reach[0]..size - reach[1]) |i| {
                for (expected[i - reach[0] .. i + reach[1] + 1]) |v| next[i] += v;
                next[i] /= @floatFromInt(reach[0] + reach[1] + 1);
            }
            expected = next;
        }
        try testing.expectEqual(3 * (window / 2) - @intFromBool(even), blur_mask.Blur.init(sigma).border());
        // High enough for a middle that is the same above and below.
        const rows = 101;
        var mask: [size * rows]u8 = @splat(0);
        for (0..rows) |y| @memset(mask[y * size + 90 .. y * size + 110], 255);
        try blur_mask.Blur.init(sigma).apply(testing.allocator, &mask, size, rows);
        const line = mask[rows / 2 * size ..][0..size];
        for (line, expected, 0..) |got, want, i| {
            errdefer std.debug.print("{d}: {d} instead of {d}\n", .{ i, got, want });
            try testing.expect(@abs(@as(f64, @floatFromInt(got)) - want) <= 0.51);
        }
    }
}

test "blurs without sense leave the mask alone, and huge ones are cut" {
    for ([_]f32{ nan, -inf, -5, 0, 0.33 }) |sigma| try testing.expectEqual(.none, std.meta.activeTag(blur_mask.Blur.init(sigma)));
    for ([_]f32{ inf, 1e30, 129 }) |sigma| try testing.expectEqual(blur_mask.Blur.init(128), blur_mask.Blur.init(sigma));
    var mask = [_]u8{ 1, 2, 3, 4 };
    try blur_mask.Blur.init(nan).apply(testing.failing_allocator, &mask, 2, 2);
    try blur_mask.Blur.init(9).apply(testing.failing_allocator, &.{}, 0, 2);
    try testing.expectEqual([_]u8{ 1, 2, 3, 4 }, mask);
}

test "the curve for sharp boxes is close to the blur of round ones" {
    const clip = clipOf(200, 160);
    const rect: Rect = .{ .x = 50, .y = 40, .w = 100, .h = 80 };
    for ([_]f32{ 2, 3, 5, 8 }) |sigma| {
        var sharp = (try shadow_mask.ofBox(testing.allocator, rect, .{}, sigma, clip)).?;
        defer sharp.deinit(testing.allocator);
        var round = (try shadow_mask.ofBox(testing.allocator, rect, .uniform(0.1, 100, 80), sigma, clip)).?;
        defer round.deinit(testing.allocator);
        var y: i32 = 0;
        while (y < 160) : (y += 1) {
            var x: i32 = 0;
            while (x < 200) : (x += 1) {
                errdefer std.debug.print("sigma {d}, {d},{d}: {d} and {d}\n", .{ sigma, x, y, alphaAt(&sharp, x, y), alphaAt(&round, x, y) });
                try testing.expect(@abs(alphaAt(&sharp, x, y) - alphaAt(&round, x, y)) <= 12);
            }
        }
    }
}

test "what a shadow leaves open is what the box itself would cover" {
    const clip = clipOf(140, 120);
    const hole: Rect = .{ .x = 30, .y = 28, .w = 80, .h = 60 };
    const outer: Rect = .{ .x = -60, .y = -60, .w = 260, .h = 240 };
    for ([_]Radii{ .{}, .uniform(14, 80, 60), radiiOf(.{ 30, 12, 8, 20, 25, 25, 30, 9 }) }) |radii| {
        for ([_]f32{ 0, 1, 3, 6 }) |sigma| {
            var inside = (try shadow_mask.ofBox(testing.allocator, hole, radii, sigma, clip)).?;
            defer inside.deinit(testing.allocator);
            var around = (try shadow_mask.around(testing.allocator, outer, hole, radii, sigma, clip, clip)).?;
            defer around.deinit(testing.allocator);
            var y: i32 = 0;
            while (y < 120) : (y += 1) {
                var x: i32 = 0;
                while (x < 140) : (x += 1) {
                    const sum = alphaAt(&inside, x, y) + alphaAt(&around, x, y);
                    errdefer std.debug.print("sigma {d}, {d},{d}: {d} and {d}\n", .{ sigma, x, y, alphaAt(&inside, x, y), alphaAt(&around, x, y) });
                    // Skia fills the two shapes in different ways.
                    try testing.expect(@abs(sum - 255) <= @as(u32, if (sigma == 0) 80 else 24));
                }
            }
        }
    }
}

test "a hole that starts above the mask is still open" {
    // Skia's edges are sorted where they start, which is not where the mask does.
    const outer: Rect = .{ .x = -30, .y = -30, .w = 160, .h = 160 };
    const clip = clipOf(100, 100);
    const all: IntClip = .{ .x0 = 0, .y0 = -29, .x1 = 100, .y1 = 100 };
    for ([_]f32{ 0, 1, 7, 13, 25 }) |up| for ([_]f32{ 3, 9, 16, 25 }) |radius| {
        const hole: Rect = .{ .x = 12, .y = -up, .w = 70, .h = 80 };
        const radii: Radii = .uniform(radius, 70, 80);
        var cut = (try shadow_mask.around(testing.allocator, outer, hole, radii, 0, clip, clip)).?;
        defer cut.deinit(testing.allocator);
        var whole = (try shadow_mask.around(testing.allocator, outer, hole, radii, 0, all, all)).?;
        defer whole.deinit(testing.allocator);
        for (0..100) |row| for (0..100) |column| {
            const x: i32 = @intCast(column);
            const y: i32 = @intCast(row);
            errdefer std.debug.print("up {d}, radius {d}: {d},{d} is {d} instead of {d}\n", .{ up, radius, x, y, alphaAt(&cut, x, y), alphaAt(&whole, x, y) });
            try testing.expect(@abs(alphaAt(&cut, x, y) - alphaAt(&whole, x, y)) <= 9);
        };
    };
}

test "a part of a mask has the pixels of the whole" {
    const all = clipOf(120, 100);
    for ([_]f32{ 0, 1.2, 5 }) |sigma| for ([_]f32{ 0, 9, 40 }) |radius| {
        const rect: Rect = .{ .x = 15, .y = -8, .w = 90, .h = 95 };
        const outer: Rect = .{ .x = -40, .y = -40, .w = 220, .h = 200 };
        const radii: Radii = .uniform(radius, rect.w, rect.h);
        for ([_]bool{ false, true }) |hole| {
            var whole = (if (hole)
                try shadow_mask.around(testing.allocator, outer, rect, radii, sigma, all, all)
            else
                try shadow_mask.ofBox(testing.allocator, rect, radii, sigma, all)).?;
            defer whole.deinit(testing.allocator);
            var top: i32 = 0;
            while (top < 100) : (top += 23) {
                const clip: IntClip = .{ .x0 = 7, .y0 = top, .x1 = 98, .y1 = @min(100, top + 23) };
                var part = (if (hole)
                    try shadow_mask.around(testing.allocator, outer, rect, radii, sigma, all, clip)
                else
                    try shadow_mask.ofBox(testing.allocator, rect, radii, sigma, clip)) orelse continue;
                defer part.deinit(testing.allocator);
                var y = clip.y0;
                while (y < clip.y1) : (y += 1) {
                    var x = clip.x0;
                    while (x < clip.x1) : (x += 1) {
                        errdefer std.debug.print("sigma {d}, radius {d}, hole {}: {d},{d}\n", .{ sigma, radius, hole, x, y });
                        try testing.expectEqual(alphaAt(&whole, x, y), alphaAt(&part, x, y));
                    }
                }
            }
        }
    };
}

test "sharp boxes are blurred from the nearest pixels, and small ones from where they are" {
    const clip = clipOf(160, 140);
    // Of 0.25 and 0.75 Chrome paints 0 and 1; a half goes up.
    for ([_]struct { f32, f32, f32, f32 }{
        // Left and right side, and what they become.
        .{ 30.25, 100.25, 30, 100 }, .{ 30.75, 100.75, 31, 101 }, .{ 30.5, 100.5, 31, 101 },
        .{ 30.25, 100.75, 30, 101 }, .{ -20.5, 60.5, -20, 61 },
    }) |c| {
        errdefer std.debug.print("{any}\n", .{c});
        for ([_]bool{ false, true }) |upright| {
            const from: Rect = if (upright) .{ .x = 30, .y = c[0], .w = 90, .h = c[1] - c[0] } else .{ .x = c[0], .y = 30, .w = c[1] - c[0], .h = 90 };
            const to: Rect = if (upright) .{ .x = 30, .y = c[2], .w = 90, .h = c[3] - c[2] } else .{ .x = c[2], .y = 30, .w = c[3] - c[2], .h = 90 };
            var a = (try shadow_mask.ofBox(testing.allocator, from, .{}, 4, clip)).?;
            defer a.deinit(testing.allocator);
            var b = (try shadow_mask.ofBox(testing.allocator, to, .{}, 4, clip)).?;
            defer b.deinit(testing.allocator);
            try testing.expectEqual(b.visible, a.visible);
            var y = a.visible.y0;
            while (y < a.visible.y1) : (y += 1) {
                var x = a.visible.x0;
                while (x < a.visible.x1) : (x += 1) try testing.expectEqual(alphaAt(&b, x, y), alphaAt(&a, x, y));
            }
        }
    }
    // Hardly any blur: too little is left without the middle.
    for ([_]f32{ 0.01, 0.1, 0.16, 0.17, 0.33 }) |sigma| for ([_]f32{ 0, 0.25, 0.5, 0.75 }) |part| {
        var thin = (try shadow_mask.ofBox(testing.allocator, .{ .x = 9 + part, .y = 9.75, .w = 80.5, .h = 60.5 }, .{}, sigma, clip)).?;
        defer thin.deinit(testing.allocator);
        try testing.expectEqual(255, alphaAt(&thin, 50, 40));
        try testing.expectEqual(0, alphaAt(&thin, 50, 72));
    };
    // Too small for its blur, so the mask is of the box itself.
    var quarter = (try shadow_mask.ofBox(testing.allocator, .{ .x = 50.25, .y = 50, .w = 20, .h = 20 }, .{}, 4, clip)).?;
    defer quarter.deinit(testing.allocator);
    var rest = (try shadow_mask.ofBox(testing.allocator, .{ .x = 50.75, .y = 50, .w = 20, .h = 20 }, .{}, 4, clip)).?;
    defer rest.deinit(testing.allocator);
    try testing.expect(quarter.stretch == null and alphaAt(&quarter, 48, 60) > alphaAt(&rest, 48, 60));
}

test "boxes that reach beyond a million pixels keep their size" {
    const end = 1_000_000;
    // The same box twice, once where all numbers are small.
    const moved = 990_000;
    const far: IntClip = .{ .x0 = end - 3000, .y0 = 0, .x1 = end, .y1 = 40 };
    const near: IntClip = .{ .x0 = far.x0 - moved, .y0 = 0, .x1 = far.x1 - moved, .y1 = 40 };
    for ([_][2]f32{ .{ 999_900, 500 }, .{ 998_000, 5000 }, .{ 999_990, 400 } }) |c| for ([_]f32{ 0, 100, 30 }) |radius| for ([_]bool{ false, true }) |upright| {
        errdefer std.debug.print("{any}, radius {d}, upright {}\n", .{ c, radius, upright });
        const a: Rect = if (upright) .{ .x = -100, .y = c[0], .w = 300, .h = c[1] } else .{ .x = c[0], .y = -100, .w = c[1], .h = 300 };
        const b: Rect = if (upright) .{ .x = -100, .y = c[0] - moved, .w = 300, .h = c[1] } else .{ .x = c[0] - moved, .y = -100, .w = c[1], .h = 300 };
        const clip_a: IntClip = if (upright) .{ .x0 = 0, .y0 = far.x0, .x1 = 40, .y1 = far.x1 } else far;
        const clip_b: IntClip = if (upright) .{ .x0 = 0, .y0 = near.x0, .x1 = 40, .y1 = near.x1 } else near;
        const radii: Radii = .uniform(radius, a.w, a.h);
        var shadow_a = (try shadow_mask.ofBox(testing.allocator, a, radii, 4, clip_a)).?;
        defer shadow_a.deinit(testing.allocator);
        var shadow_b = (try shadow_mask.ofBox(testing.allocator, b, radii, 4, clip_b)).?;
        defer shadow_b.deinit(testing.allocator);
        try expectMoved(&shadow_a, &shadow_b, clip_b, if (upright) .{ 0, moved } else .{ moved, 0 });

        const widths: geometry.BorderWidths = .{ .top = 3, .right = 5, .bottom = 7, .left = 9 };
        const inner_a = a.inset(widths);
        const inner_b = b.inset(widths);
        const inner_radii = radii.insetEdges(3, 5, 7, 9, inner_a.w, inner_a.h);
        var ring_a = (try box_ring.coverage(testing.allocator, a, radii, widths, inner_a, inner_radii, clip_a)).?;
        defer ring_a.deinit(testing.allocator);
        var ring_b = (try box_ring.coverage(testing.allocator, b, radii, widths, inner_b, inner_radii, clip_b)).?;
        defer ring_b.deinit(testing.allocator);
        try expectMoved(&ring_a, &ring_b, clip_b, if (upright) .{ 0, moved } else .{ moved, 0 });
    };
}

/// `a` is as `b`, which has the pixels of `clip`, but `by` further away.
fn expectMoved(a: *const Mask, b: *const Mask, clip: IntClip, by: [2]i32) !void {
    if (a.stretch) |s| try testing.expect(s.wider >= 0 and s.higher >= 0);
    var y = clip.y0;
    while (y < clip.y1) : (y += 1) {
        var x = clip.x0;
        while (x < clip.x1) : (x += 1) {
            errdefer std.debug.print("{d},{d}\n", .{ x, y });
            try testing.expectEqual(alphaAt(b, x, y), alphaAt(a, x + by[0], y + by[1]));
        }
    }
}

test "masks that are too large are an error, and nothing in sight is no mask" {
    const none = testing.failing_allocator;
    const large: Rect = .{ .x = 0, .y = 0, .w = 6000, .h = 6000 };
    const round: Radii = .uniform(3000, 6000, 6000);
    try testing.expectError(error.MaskTooLarge, shadow_mask.ofBox(none, large, round, 4, clipOf(5000, 5000)));
    try testing.expectError(error.MaskTooLarge, shadow_mask.around(none, large, .{ .x = 9, .y = 9, .w = 50, .h = 50 }, .{}, 4, clipOf(5000, 5000), clipOf(9, 9)));
    try testing.expectEqual(null, try shadow_mask.ofBox(none, .{ .x = 200, .y = 0, .w = 50, .h = 50 }, .{}, 4, clipOf(100, 100)));
    try testing.expectEqual(null, try shadow_mask.ofBox(none, .{ .x = 200, .y = 0, .w = 50, .h = 50 }, .uniform(9, 50, 50), 4, clipOf(100, 100)));
    // Large boxes with small corners need only a small mask.
    var folded = (try shadow_mask.ofBox(testing.allocator, large, .uniform(20, 6000, 6000), 4, clipOf(5000, 5000))).?;
    defer folded.deinit(testing.allocator);
    try testing.expect(folded.alphas.len < 20_000);
    try testing.expectEqual(255, folded.at(4000, 3000).alpha);
}

test "sharp boxes whose sides lie where numbers have gaps keep their coverage" {
    const clip = clipOf(8, 8);
    // Next to these, 32 bits have no halves, or not even each whole number.
    for ([_]f32{ -4_194_303.5, -4_194_304.5, -8_388_607.5, -8_388_609, -8_388_611, -16_777_218 }) |far| {
        for ([_]f32{ 1, 1.25, 1.5, 2, 3.5, 5 }) |end| for ([_]f32{ 0.02, 0.125, 0.16 }) |sigma| for ([_]bool{ false, true }) |upright| {
            const long = end - far;
            const rect: Rect = if (upright) .{ .x = 0, .y = far, .w = 10, .h = long } else .{ .x = far, .y = 0, .w = long, .h = 10 };
            errdefer std.debug.print("{any}, sigma {d}\n", .{ rect, sigma });
            var mask = (try shadow_mask.ofBox(testing.allocator, rect, .{}, sigma, clip)).?;
            defer mask.deinit(testing.allocator);
            // Such a blur stays within a pixel. The side itself is where the sum of 32 bits is.
            const side = far + long;
            for (0..8) |i| {
                const at: i32 = @intCast(i);
                const start: f32 = @floatFromInt(i);
                const alpha = if (upright) alphaAt(&mask, 3, at) else alphaAt(&mask, at, 3);
                if (start + 1 <= side) try testing.expectEqual(255, alpha);
                if (start >= side) try testing.expectEqual(0, alpha);
            }
        };
    }
}

test "a middle that is repeated must be in the mask" {
    const bounds: IntClip = .{ .x0 = -5, .y0 = 7, .x1 = -2, .y1 = 11 };
    const good: Mask.Stretch = .{ .column = 2, .row = 3, .wider = 9, .higher = 9 };
    try testing.expect(good.fits(bounds));
    for ([_]Mask.Stretch{
        .{ .column = 3, .row = 3, .wider = 9, .higher = 9 },  .{ .column = 2, .row = 4, .wider = 9, .higher = 9 },
        .{ .column = -1, .row = 3, .wider = 9, .higher = 9 }, .{ .column = 2, .row = -1, .wider = 9, .higher = 9 },
        .{ .column = 2, .row = 3, .wider = -1, .higher = 9 }, .{ .column = 2, .row = 3, .wider = 9, .higher = -1 },
    }) |bad| try testing.expect(!bad.fits(bounds));
    // Nobody asks for one that is not.
    try testing.expect((Mask.Stretch{ .column = 3, .row = 4, .wider = 0, .higher = 0 }).fits(bounds));
}
