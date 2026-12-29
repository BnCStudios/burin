const std = @import("std");
const synthetic = @import("synthetic.zig");
const ttf = @import("ttf.zig");
const aa_path = @import("aa_path.zig");
const Point = @import("aa_edge.zig").Point;
const cache = @import("cache.zig");
const contrast = @import("contrast.zig");
const glyph_mod = @import("glyph.zig");
const hint_metrics = @import("hint_metrics.zig");
const Program = @import("bytecode_glyph.zig").Program;
const testing = std.testing;

fn expectMask(expected: glyph_mod.Mask, rows: []const []const u8, mask: glyph_mod.Mask) !void {
    errdefer {
        std.debug.print("at {d},{d}\n", .{ mask.x, mask.y });
        for (0..mask.height) |y| std.debug.print("{any}\n", .{mask.pixels[y * mask.width ..][0..mask.width]});
    }
    try testing.expectEqual(expected.x, mask.x);
    try testing.expectEqual(expected.y, mask.y);
    try testing.expectEqual(rows.len, mask.height);
    for (rows, 0..) |row, y| try testing.expectEqualSlices(u8, row, mask.pixels[y * mask.width ..][0..mask.width]);
}

const Shapes = struct {
    bytes: []u8,
    font: ttf.Font,

    fn init() !Shapes {
        const bytes = try synthetic.build(testing.allocator, .{ .capitals = true });
        errdefer testing.allocator.free(bytes);
        return .{ .bytes = bytes, .font = try .parse(bytes) };
    }

    fn deinit(self: *Shapes) void {
        testing.allocator.free(self.bytes);
    }

    /// Glyph 1 is a box from 100 to 600 and from 0 to 700.
    fn box(self: *const Shapes, metrics: ?*const hint_metrics.Metrics, options: glyph_mod.Options) !glyph_mod.Mask {
        return glyph_mod.rasterize(testing.allocator, self.font, 1, if (metrics) |m| .{ .automatic = .{ .metrics = m, .non_base = false } } else .none, options);
    }
};

test "the coverage of a glyph is exact" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    // 0.5 to 3, and 3.5 high.
    var plain = try shapes.box(null, .{ .size = 5 });
    defer plain.deinit(testing.allocator);
    const top = [_]u8{ 63, 127, 127 };
    const row = [_]u8{ 127, 255, 255 };
    try expectMask(.{ .x = 0, .y = -4 }, &.{ &top, &row, &row, &row }, plain);
    // Three quarters further: 1.25 to 3.75.
    var moved = try shapes.box(null, .{ .size = 5, .offset = 3 });
    defer moved.deinit(testing.allocator);
    const moved_top = [_]u8{ 95, 127, 95 };
    const moved_row = [_]u8{ 191, 255, 191 };
    try expectMask(.{ .x = 1, .y = -4 }, &.{ &moved_top, &moved_row, &moved_row, &moved_row }, moved);
}

test "hinting puts horizontal edges on whole pixels" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const metrics = try hint_metrics.measure(arena.allocator(), shapes.font, .latin);
    var mask = try shapes.box(&metrics, .{ .size = 5 });
    defer mask.deinit(testing.allocator);
    // The box is as high as capitals, 3.5, which becomes 4. The sides stay.
    const row = [_]u8{ 127, 255, 255 };
    try expectMask(.{ .x = 0, .y = -4 }, &.{ &row, &row, &row, &row }, mask);
}

test "a symbol moves to where one of its sides meets a pixel" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const metrics = try hint_metrics.measure(arena.allocator(), shapes.font, .symbol);
    var mask = try shapes.box(&metrics, .{ .size = 13 });
    defer mask.deinit(testing.allocator);
    // Designed from 1.3 to 7.8. An eighth of a pixel further it still has its width.
    try testing.expectEqual([4]i32{ 1, -10, 7, 10 }, [4]i32{ mask.x, mask.y, @intCast(mask.width), @intCast(mask.height) });
    for ([_]u8{ 147, 255, 255, 255, 255, 255, 235 }, mask.pixels[7..14]) |want, got| {
        try testing.expect(@abs(@as(i32, want) - got) <= 1);
    }
}

test "letters may take whole pixels to the side as well" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const metrics = try hint_metrics.measure(arena.allocator(), shapes.font, .latin);
    const automatic: glyph_mod.Automatic = .{ .metrics = &metrics, .whole = true };
    var mask = try glyph_mod.rasterize(testing.allocator, shapes.font, 1, .{ .automatic = automatic }, .{ .size = 14 });
    defer mask.deinit(testing.allocator);
    // Designed from 1.4 to 8.4 and 9.8 high.
    try expectMask(.{ .x = 1, .y = -10 }, &@as([10][]const u8, @splat(&@as([7]u8, @splat(255)))), mask);
    // The space after the box shrinks with it, from 9.8.
    try testing.expectEqual(9, try glyph_mod.fittedAdvance(testing.allocator, shapes.font, 1, automatic, 14));
    try testing.expectEqual(10, glyph_mod.scaledAdvance(shapes.font, 1, 14));
    // Slanted letters keep their widths.
    var italic = automatic;
    italic.italic = true;
    try testing.expectEqual(10, try glyph_mod.fittedAdvance(testing.allocator, shapes.font, 1, italic, 14));
}

test "a bar with a serif below it is fitted like any other, as FreeType does" {
    // A bar from 600 to 700 with a serif down to 500, on a stem with a thin foot.
    const outline = [_]synthetic.Point{
        .{ .x = 100, .y = 500 }, .{ .x = 100, .y = 700 }, .{ .x = 700, .y = 700 }, .{ .x = 700, .y = 600 }, .{ .x = 450, .y = 600 },
        .{ .x = 450, .y = 40 },  .{ .x = 600, .y = 40 },  .{ .x = 600, .y = 0 },   .{ .x = 200, .y = 0 },   .{ .x = 200, .y = 40 },
        .{ .x = 350, .y = 40 },  .{ .x = 350, .y = 600 }, .{ .x = 200, .y = 600 }, .{ .x = 200, .y = 500 },
    };
    const bytes = try synthetic.build(testing.allocator, .{ .capitals = true, .outline = &outline });
    defer testing.allocator.free(bytes);
    const font: ttf.Font = try .parse(bytes);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const metrics = try hint_metrics.measure(arena.allocator(), font, .latin);
    const automatic: glyph_mod.Automatic = .{ .metrics = &metrics, .whole = true };
    var mask = try glyph_mod.rasterize(testing.allocator, font, 1, .{ .automatic = automatic }, .{ .size = 24 });
    defer mask.deinit(testing.allocator);
    // Designed 2.4 thick. FreeType makes it 2 and 10/64, which is a quarter in
    // the third row, and would leave it at 2.4 if the serif still counted.
    for ([_]u8{ 255, 255, 64, 0 }, 0..) |want, y| try testing.expectEqual(want, mask.pixels[y * mask.width + 10]);
}

test "every glyph has the style of its script" {
    const gpa = testing.allocator;
    for ([_]bool{ false, true }) |ligature| {
        const bytes = try synthetic.build(gpa, .{ .ligature = ligature });
        defer gpa.free(bytes);
        const font: ttf.Font = try .parse(bytes);
        const styles = try hint_metrics.styles(gpa, font, &.init(font));
        defer gpa.free(styles);
        try testing.expectEqual(.latin, styles[font.glyphIndex('A')].script);
        try testing.expectEqual(.symbol, styles[0].script);
        // The triangle is a symbol until it stands for letters.
        try testing.expectEqual(@as(hint_metrics.Script, if (ligature) .latin else .symbol), styles[font.glyphIndex(0x1F600)].script);
    }
}

test "a slanted and a thickened glyph" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    var slanted = try shapes.box(null, .{ .size = 40, .oblique = true });
    defer slanted.deinit(testing.allocator);
    // 28 high, so the top is 7 further to the right.
    try testing.expectEqual([4]i32{ 4, -28, 27, 28 }, [4]i32{ slanted.x, slanted.y, @intCast(slanted.width), @intCast(slanted.height) });
    try testing.expectEqual(0, slanted.pixels[0]);
    try testing.expectEqual(255, slanted.pixels[27 - 4]);
    var plain = try shapes.box(null, .{ .size = 40 });
    defer plain.deinit(testing.allocator);
    var thick = try shapes.box(null, .{ .size = 40, .bold = true });
    defer thick.deinit(testing.allocator);
    try testing.expect(thick.width > plain.width and thick.width <= plain.width + 4);
}

test "glyph sizes without sense draw nothing" {
    var shapes: Shapes = try .init();
    defer shapes.deinit();
    for ([_]f32{ 0, -1, std.math.nan(f32), std.math.inf(f32), glyph_mod.max_size + 1 }) |size| {
        const mask = try shapes.box(null, .{ .size = size });
        try testing.expectEqual(0, mask.pixels.len);
    }
}

test "a glyph that is too wide to draw has no mask" {
    // At 1000 pixels a unit is a pixel. The widest row that can be drawn has 4004.
    for ([_]struct { i16, u32 }{ .{ 2002, 4004 }, .{ 2003, 0 }, .{ 2500, 0 } }) |c| {
        const outline = [_]synthetic.Point{ .{ .x = -c[0], .y = 0 }, .{ .x = -c[0], .y = 100 }, .{ .x = c[0], .y = 100 }, .{ .x = c[0], .y = 0 } };
        const bytes = try synthetic.build(testing.allocator, .{ .outline = &outline });
        defer testing.allocator.free(bytes);
        var mask = try glyph_mod.rasterize(testing.allocator, try .parse(bytes), 1, .none, .{ .size = 1000 });
        defer mask.deinit(testing.allocator);
        try testing.expectEqual(c[1], mask.width);
        try testing.expectEqual(c[1] * 100, mask.pixels.len);
        for (mask.pixels) |v| try testing.expectEqual(255, v);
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
        try path.moveTo(testing.allocator, .{ .x = b.x0, .y = b.y0 });
        try path.lineTo(testing.allocator, if (b.back) .{ .x = b.x0, .y = b.y1 } else .{ .x = b.x1, .y = b.y0 });
        try path.lineTo(testing.allocator, .{ .x = b.x1, .y = b.y1 });
        try path.lineTo(testing.allocator, if (b.back) .{ .x = b.x1, .y = b.y0 } else .{ .x = b.x0, .y = b.y1 });
        try path.lineTo(testing.allocator, .{ .x = b.x0, .y = b.y0 });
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
            try path.moveTo(testing.allocator, points[0]);
            for (points[1..]) |p| try path.lineTo(testing.allocator, p);
            try path.lineTo(testing.allocator, points[0]);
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

test "a path that starts above the area, or at its top, has the same coverage in it" {
    const width = 70;
    const height = 90;
    var path: aa_path.Path = .{};
    defer path.deinit(testing.allocator);
    // A box with a round hole; the curves of the hole end at different heights.
    try path.moveTo(testing.allocator, .{ .x = 0, .y = 0 });
    for ([_]Point{ .{ .x = width, .y = 0 }, .{ .x = width, .y = height }, .{ .x = 0, .y = height } }) |p| try path.lineTo(testing.allocator, p);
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
    var part: [width * height]u8 = undefined;
    for (1..height) |y0| {
        const area: aa_path.Bounds = .{ .x0 = 0, .y0 = @intCast(y0), .x1 = width, .y1 = height };
        try expectCrop(path, .{ .x0 = 0, .y0 = 0, .x1 = width, .y1 = height }, &whole, area, &part);
    }
}

test "coordinates that are too large for a mask do not break the walk" {
    var path: aa_path.Path = .{};
    defer path.deinit(testing.allocator);
    try path.moveTo(testing.allocator, .{ .x = 0, .y = -1e9 });
    try path.lineTo(testing.allocator, .{ .x = 4, .y = 1e9 });
    try path.quadTo(testing.allocator, .{ .x = 5, .y = 0 }, .{ .x = 4, .y = -1e9 });
    try testing.expectEqual(null, path.bounds());
    var pixels: [16]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = 4, .y1 = 4 }, &pixels);
}

test "a glyph is thickened outwards, whichever way it winds and whoever fitted it" {
    const right = [_]synthetic.Point{ .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 700 }, .{ .x = 600, .y = 700 }, .{ .x = 600, .y = 0 } };
    const left = [_]synthetic.Point{ .{ .x = 100, .y = 0 }, .{ .x = 600, .y = 0 }, .{ .x = 600, .y = 700 }, .{ .x = 100, .y = 700 } };
    for ([_][]const synthetic.Point{ &right, &left }) |outline| {
        const bytes = try synthetic.build(testing.allocator, .{ .outline = outline, .instructions = .{ .font = &.{0x18} } });
        defer testing.allocator.free(bytes);
        const font: ttf.Font = try .parse(bytes);
        const program = (try Program.create(testing.allocator, font, 40)).?;
        defer program.destroy(testing.allocator);
        for ([_]glyph_mod.Hinting{ .none, .{ .program = program } }) |hinting| {
            var plain = try glyph_mod.rasterize(testing.allocator, font, 1, hinting, .{ .size = 40 });
            defer plain.deinit(testing.allocator);
            var thick = try glyph_mod.rasterize(testing.allocator, font, 1, hinting, .{ .size = 40, .bold = true });
            defer thick.deinit(testing.allocator);
            try testing.expectEqual([2]u32{ 20, 28 }, [2]u32{ plain.width, plain.height });
            try testing.expectEqual([2]u32{ 22, 30 }, [2]u32{ thick.width, thick.height });
        }
    }
}

fn testKey(glyph: u16) cache.Key {
    return .{ .face = 0, .glyph = glyph, .size = 0, .offset = 0, .oblique = false, .bold = false, .whole = false };
}

test "the glyphs not used for longest are forgotten first" {
    const gpa = testing.allocator;
    var glyphs: cache.GlyphCache = .{ .max_entries = 3, .max_bytes = 800 };
    defer glyphs.deinit(gpa);
    for (1..4) |i| _ = try glyphs.put(gpa, testKey(@intCast(i)), .{ .pixels = try gpa.alloc(u8, 10) });
    try testing.expect(glyphs.get(testKey(1)) != null);
    _ = try glyphs.put(gpa, testKey(4), .{ .pixels = try gpa.alloc(u8, 10) });
    try testing.expectEqual(null, glyphs.get(testKey(2)));
    for ([_]u16{ 1, 3, 4 }) |g| try testing.expect(glyphs.get(testKey(g)) != null);

    // The number of bytes is limited as well.
    glyphs.max_entries = 100;
    for (5..20) |i| _ = try glyphs.put(gpa, testKey(@intCast(i)), .{ .pixels = try gpa.alloc(u8, 100) });
    try testing.expectEqual(800, glyphs.bytes);
    try testing.expectEqual(8, glyphs.count());
    try testing.expect(glyphs.get(testKey(19)) != null);
    var large: [101]u8 = undefined;
    try testing.expect(!glyphs.fits(.{ .pixels = &large }));
}

test "coverage depends on the brightness of the text" {
    const tables: contrast.Tables = .init(0.2, 1.1875);
    const black = tables.forColor(0, 0, 0);
    const white = tables.forColor(255, 255, 255);
    for (0..255) |i| {
        try testing.expect(black[i] <= black[i + 1] and white[i] <= white[i + 1]);
    }
    // As Chrome draws them.
    try testing.expectEqual([5]u8{ 0, 64, 125, 187, 255 }, [5]u8{ black[0], black[64], black[128], black[192], black[255] });
    try testing.expectEqual([5]u8{ 0, 80, 143, 201, 255 }, [5]u8{ white[0], white[64], white[128], white[192], white[255] });
    // Green looks brighter than blue.
    try testing.expectEqual(tables.forColor(0, 255, 0), tables.forColor(180, 180, 180));
    try testing.expectEqual(tables.forColor(0, 0, 255), black);
}

/// Fills parts of `whole` by themselves: `columns`, and of these every range of rows. All pixels must
/// be as they are in it.
fn expectCrops(path: aa_path.Path, whole: aa_path.Bounds, columns: []const [2]i32) !void {
    const gpa = testing.allocator;
    const all = try gpa.alloc(u8, whole.width() * whole.height());
    defer gpa.free(all);
    try aa_path.fill(gpa, path, whole, all);
    const buffer = try gpa.alloc(u8, all.len);
    defer gpa.free(buffer);
    for (columns) |column| {
        var y0 = whole.y0;
        while (y0 < whole.y1) : (y0 += 1) {
            var y1 = y0 + 1;
            while (y1 <= whole.y1) : (y1 += 1) {
                try expectCrop(path, whole, all, .{ .x0 = column[0], .y0 = y0, .x1 = column[1], .y1 = y1 }, buffer);
            }
        }
    }
}

fn expectCrop(path: aa_path.Path, whole: aa_path.Bounds, all: []const u8, area: aa_path.Bounds, buffer: []u8) !void {
    const width = area.width();
    const part = buffer[0 .. width * area.height()];
    try aa_path.fill(testing.allocator, path, area, part);
    for (0..area.height()) |y| {
        const start = (y + @as(usize, @intCast(area.y0 - whole.y0))) * whole.width() + @as(usize, @intCast(area.x0 - whole.x0));
        for (all[start..][0..width], part[y * width ..][0..width], 0..) |want, got, x| {
            errdefer std.debug.print("{any}: {d},{d} is {d} instead of {d}\n", .{ area, area.x0 + @as(i32, @intCast(x)), area.y0 + @as(i32, @intCast(y)), got, want });
            try testing.expectEqual(want, got);
        }
    }
}

fn polygon(points: []const Point) !aa_path.Path {
    var path: aa_path.Path = .{};
    errdefer path.deinit(testing.allocator);
    try path.moveTo(testing.allocator, points[0]);
    for (points[1..]) |p| try path.lineTo(testing.allocator, p);
    return path;
}

test "a rectangle that leaves the area has the same coverage in it" {
    var path = try polygon(&.{ .{ .x = 0, .y = 0 }, .{ .x = 8, .y = 0 }, .{ .x = 8, .y = 0.5 }, .{ .x = 0, .y = 0.5 } });
    defer path.deinit(testing.allocator);
    var half: [4]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 1, .y0 = 0, .x1 = 5, .y1 = 1 }, &half);
    try testing.expectEqualSlices(u8, &.{ 127, 127, 127, 127 }, &half);

    var other = try polygon(&.{ .{ .x = 1.25, .y = 1.5 }, .{ .x = 8.75, .y = 1.5 }, .{ .x = 8.75, .y = 4.25 }, .{ .x = 1.25, .y = 4.25 } });
    defer other.deinit(testing.allocator);
    // The areas also go past the rectangle.
    try expectCrops(other, .{ .x0 = 0, .y0 = 0, .x1 = 12, .y1 = 6 }, &.{ .{ 0, 12 }, .{ 1, 9 }, .{ 2, 8 }, .{ 0, 4 }, .{ 5, 12 }, .{ 9, 12 }, .{ 1, 3 }, .{ 8, 10 } });
    var all: [12 * 6]u8 = undefined;
    try aa_path.fill(testing.allocator, other, .{ .x0 = 0, .y0 = 0, .x1 = 12, .y1 = 6 }, &all);
    try testing.expectEqualSlices(u8, &.{ 0, 95, 127, 127, 127, 127, 127, 127, 95, 0, 0, 0 }, all[12..24]);
    try testing.expectEqualSlices(u8, &.{ 0, 191, 255, 255, 255, 255, 255, 255, 191, 0, 0, 0 }, all[24..36]);
}

test "a rectangle between pixel rows has the same coverage in a narrow area" {
    var path = try polygon(&.{ .{ .x = 0, .y = 0.0625 }, .{ .x = 4, .y = 0.0625 }, .{ .x = 4, .y = 0.9375 }, .{ .x = 0, .y = 0.9375 } });
    defer path.deinit(testing.allocator);
    var whole: [4]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = 4, .y1 = 1 }, &whole);
    try testing.expectEqualSlices(u8, &.{ 223, 223, 223, 223 }, &whole);
    var narrow: [2]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 1, .y0 = 0, .x1 = 3, .y1 = 1 }, &narrow);
    try testing.expectEqualSlices(u8, &.{ 223, 223 }, &narrow);
    try expectCrops(path, .{ .x0 = -1, .y0 = -1, .x1 = 40, .y1 = 2 }, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 0, 4 }, .{ 3, 5 }, .{ -1, 40 } });
}

test "a shape that leaves the area at its sides has the same coverage in it" {
    var triangle = try polygon(&.{ .{ .x = -4, .y = 0 }, .{ .x = 8, .y = 0 }, .{ .x = 4, .y = 8 } });
    defer triangle.deinit(testing.allocator);
    var pixels: [8 * 8]u8 = undefined;
    try aa_path.fill(testing.allocator, triangle, .{ .x0 = 0, .y0 = 0, .x1 = 8, .y1 = 8 }, &pixels);
    // The left edge enters the area in the fourth row.
    for (0..4) |y| try testing.expectEqual(255, pixels[y * 8]);
    const narrow = [_][2]i32{ .{ 0, 8 }, .{ -4, 4 }, .{ -1, 1 }, .{ 2, 5 }, .{ 7, 8 } };
    try expectCrops(triangle, .{ .x0 = -4, .y0 = 0, .x1 = 8, .y1 = 8 }, &narrow);

    // Edges that cross many pixels of a row, for a convex shape and for one that is not. Some areas
    // are as small as those of small shapes, which round in another way.
    const crops = [_][2]i32{ .{ 0, 40 }, .{ 7, 60 }, .{ -20, 30 }, .{ 20, 60 }, .{ 0, 8 }, .{ 25, 40 }, .{ 59, 60 } };
    var slab = try polygon(&.{ .{ .x = -20, .y = 0.25 }, .{ .x = 60, .y = 3 }, .{ .x = 60, .y = 9.5 }, .{ .x = -20, .y = 5 } });
    defer slab.deinit(testing.allocator);
    try expectCrops(slab, .{ .x0 = -20, .y0 = 0, .x1 = 60, .y1 = 10 }, &crops);
    var arrow = try polygon(&.{ .{ .x = -20, .y = 0.25 }, .{ .x = 60, .y = 5 }, .{ .x = -20, .y = 9.5 }, .{ .x = 30, .y = 5 } });
    defer arrow.deinit(testing.allocator);
    try expectCrops(arrow, .{ .x0 = -20, .y0 = 0, .x1 = 60, .y1 = 10 }, &crops);
}

test "a convex shape that goes on below the area has the same coverage in it" {
    var path = try polygon(&.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 2 }, .{ .x = 8, .y = 4 }, .{ .x = 2.75, .y = 4 }, .{ .x = 0, .y = 1.25 } });
    defer path.deinit(testing.allocator);
    var whole: [10 * 4]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 4 }, &whole);
    try testing.expectEqual(255, whole[10]);
    var top: [10 * 2]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 2 }, &top);
    try testing.expectEqualSlices(u8, whole[0..20], &top);
}

test "edges that cross above the area have the same coverage in it" {
    var path = try polygon(&.{ .{ .x = 0, .y = 0 }, .{ .x = 16, .y = 4 }, .{ .x = -4, .y = 4 }, .{ .x = 12, .y = 0 } });
    defer path.deinit(testing.allocator);
    var whole: [20 * 4]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = -4, .y0 = 0, .x1 = 16, .y1 = 4 }, &whole);
    try testing.expectEqual(64, whole[20 + 8]);
    var below: [20 * 3]u8 = undefined;
    try aa_path.fill(testing.allocator, path, .{ .x0 = -4, .y0 = 1, .x1 = 16, .y1 = 4 }, &below);
    try testing.expectEqualSlices(u8, whole[20..], &below);
}

test "every part of a shape looks as it does in the whole" {
    const shapes = [_][]const Point{
        // Convex: the one above, a small one with many corners, and a large one.
        &.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 2 }, .{ .x = 8, .y = 4 }, .{ .x = 2.75, .y = 4 }, .{ .x = 0, .y = 1.25 } },
        &.{ .{ .x = 5.3, .y = 0.2 }, .{ .x = 9.1, .y = 0.9 }, .{ .x = 12.6, .y = 3.4 }, .{ .x = 13.2, .y = 6.3 }, .{ .x = 9.7, .y = 9.6 }, .{ .x = 4.1, .y = 10.4 }, .{ .x = 0.6, .y = 6.1 }, .{ .x = 0.9, .y = 3.2 } },
        &.{ .{ .x = 3, .y = 0.3 }, .{ .x = 38.5, .y = 1.6 }, .{ .x = 44.2, .y = 4.1 }, .{ .x = 41, .y = 9.4 }, .{ .x = 20.4, .y = 11.8 }, .{ .x = 0.3, .y = 7.2 } },
        // Edges that cross: the one above, a small star, and a large shape.
        &.{ .{ .x = 0, .y = 0 }, .{ .x = 16, .y = 4 }, .{ .x = -4, .y = 4 }, .{ .x = 12, .y = 0 } },
        &.{ .{ .x = 7.2, .y = 0.1 }, .{ .x = 11.6, .y = 11.7 }, .{ .x = 0.2, .y = 4.4 }, .{ .x = 14.1, .y = 4.6 }, .{ .x = 2.7, .y = 11.9 } },
        &.{ .{ .x = 0.4, .y = 0.6 }, .{ .x = 45.3, .y = 9.7 }, .{ .x = 30.2, .y = 0.2 }, .{ .x = 3.6, .y = 11.3 }, .{ .x = 41.5, .y = 3.1 }, .{ .x = 12.8, .y = 10.9 } },
        // Rectangles, one of them narrower than those that Skia draws as such.
        &.{ .{ .x = 0.3, .y = 0.7 }, .{ .x = 41.6, .y = 0.7 }, .{ .x = 41.6, .y = 5.4 }, .{ .x = 0.3, .y = 5.4 } },
        &.{ .{ .x = 0.3, .y = 0.7 }, .{ .x = 1.6, .y = 0.7 }, .{ .x = 1.6, .y = 5.4 }, .{ .x = 0.3, .y = 5.4 } },
    };
    for (shapes, 0..) |points, i| for ([_]bool{ false, true }) |curved| {
        errdefer std.debug.print("shape {d}, curved: {}\n", .{ i, curved });
        var path: aa_path.Path = .{};
        defer path.deinit(testing.allocator);
        try path.moveTo(testing.allocator, points[0]);
        // The same corners, or curves that every second one bends.
        for (points[1..], 1..) |p, k| {
            if (!curved) try path.lineTo(testing.allocator, p) else if (k % 2 == 0) try path.quadTo(testing.allocator, points[k - 1], p);
        }
        // With pixels on every side that nothing covers.
        var whole = path.bounds().?;
        whole = .{ .x0 = whole.x0 - 2, .y0 = whole.y0 - 1, .x1 = whole.x1 + 2, .y1 = whole.y1 + 1 };
        var columns: [64][2]i32 = undefined;
        var count: usize = 0;
        var x0 = whole.x0;
        while (x0 < whole.x1) : (x0 += 7) for ([_]i32{ 1, 3, 10, 33, 60 }) |width| {
            columns[count] = .{ x0, @min(x0 + width, whole.x1) };
            count += 1;
        };
        try expectCrops(path, whole, columns[0..count]);
    };
}

test "a small part of a very tall shape looks as it does in the whole" {
    // The one that is not convex crosses itself near -2038, in the second part.
    const convex = [_]Point{ .{ .x = 0, .y = -3900 }, .{ .x = 20, .y = -3899.5 }, .{ .x = 24, .y = 90 }, .{ .x = 7, .y = 90.5 } };
    const crossing = [_]Point{ .{ .x = 0, .y = -3900 }, .{ .x = 24, .y = 90 }, .{ .x = 0, .y = 90 }, .{ .x = 21, .y = -3900 } };
    for ([_][]const Point{ &convex, &crossing }) |points| {
        var path = try polygon(points);
        defer path.deinit(testing.allocator);
        const whole = path.bounds().?;
        const all = try testing.allocator.alloc(u8, whole.width() * whole.height());
        defer testing.allocator.free(all);
        try aa_path.fill(testing.allocator, path, whole, all);
        var buffer: [24 * 16]u8 = undefined;
        for ([_]i32{ whole.y0, -2044, -7, whole.y1 - 16 }) |y0| for ([_][2]i32{ .{ 0, 24 }, .{ 5, 9 } }) |column| {
            try expectCrop(path, whole, all, .{ .x0 = column[0], .y0 = y0, .x1 = column[1], .y1 = y0 + 16 }, &buffer);
        };
    }
}

test "a part of a shape far wider than any area is drawn" {
    // Four pixels high everywhere, and one higher after 3000 to the side.
    var path = try polygon(&.{ .{ .x = -6000, .y = 0 }, .{ .x = 6000, .y = 4 }, .{ .x = 6000, .y = 8 }, .{ .x = -6000, .y = 4 } });
    defer path.deinit(testing.allocator);
    for ([_]bool{ false, true }) |second| {
        // Another contour, out of the way, for the walk of shapes that are not convex.
        if (second) {
            try path.moveTo(testing.allocator, .{ .x = 6500, .y = 0 });
            for ([_]Point{ .{ .x = 6600, .y = 0 }, .{ .x = 6600, .y = 8 } }) |p| try path.lineTo(testing.allocator, p);
        }
        var pixels: [20 * 8]u8 = undefined;
        try aa_path.fill(testing.allocator, path, .{ .x0 = 0, .y0 = 0, .x1 = 20, .y1 = 8 }, &pixels);
        for (pixels, 0..) |got, i| {
            const want: i32 = if (i / 20 >= 2 and i / 20 < 6) 255 else 0;
            errdefer std.debug.print("{d},{d}: {d} instead of {d}\n", .{ i % 20, i / 20, got, want });
            // The steepness of an edge has 16 bits after the point, which add up along 3000 pixels.
            try testing.expect(@abs(want - got) <= 12);
        }
    }
}

test "parts of a glyph are placed alike by offsets and by points, in every way to draw" {
    const words = 0x1;
    const offsets = 0x2;
    const scale = 0x8;
    const more = 0x20;
    const scaled = 0x800;
    const half = 0x2000;
    const box = [_]u16{ words | offsets | more, 1, 0, 0 };
    // A box, and one of half its size on its upper left corner: the first point of the small one,
    // at 50,0, on the second of the large one, at 100,700.
    const ways = [_][]const u16{
        &(box ++ [_]u16{ words | offsets | scale, 1, 50, 700, half }),
        &(box ++ [_]u16{ words | offsets | scale | scaled, 1, 100, 1400, half }),
        &(box ++ [_]u16{ words | scale, 1, 1, 0, half }),
        &(box ++ [_]u16{ scale, 1, 1 << 8 | 0, half }),
    };
    // The last glyph has that as a part, at half its size.
    const outer = [_]u16{ words | offsets | scale, 3, 100, 60, half };
    // At this size a unit is a whole number of 1/64 pixels, so that nothing is rounded.
    const size = 62.5;
    const gpa = testing.allocator;
    const Drawn = struct { x: i32, y: i32, width: u32, height: u32, pixels: []u8 };
    var wanted: [2][4]?Drawn = @splat(@splat(null));
    defer for (wanted) |of_glyph| for (of_glyph) |mask| if (mask) |m| gpa.free(m.pixels);
    for (ways, 0..) |way, i| {
        const bytes = try synthetic.build(gpa, .{ .parts = .{ way, &outer }, .instructions = .{ .font = &.{0x18} } });
        defer gpa.free(bytes);
        const font: ttf.Font = try .parse(bytes);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const outline = try font.decodeGlyph(arena.allocator(), 3);
        try testing.expectEqual([4]f32{ 100, 0, 600, 1050 }, [4]f32{ outline.x_min, outline.y_min, outline.x_max, outline.y_max });
        const metrics = try hint_metrics.measure(arena.allocator(), font, .latin);
        const program = (try Program.create(gpa, font, size)).?;
        defer program.destroy(gpa);
        for ([_]u16{ 3, 4 }, 0..) |glyph, g| for ([_]glyph_mod.Hinting{ .none, .{ .automatic = .{ .metrics = &metrics } }, .{ .program = program }, .{ .program = program } }, 0..) |hinting, k| {
            errdefer std.debug.print("way {d}, glyph {d}, hinting {d}\n", .{ i, glyph, k });
            const mask = try glyph_mod.rasterize(gpa, font, glyph, hinting, .{ .size = size, .oblique = k == 3 });
            const drawn: Drawn = .{ .x = mask.x, .y = mask.y, .width = mask.width, .height = mask.height, .pixels = mask.pixels };
            if (i == 0) {
                wanted[g][k] = drawn;
                try testing.expect(mask.pixels.len > 0);
                // Without the hinter, the instructions of a font that has none change nothing.
                if (k == 2) try testing.expectEqualSlices(u8, wanted[g][0].?.pixels, mask.pixels);
                continue;
            }
            defer gpa.free(mask.pixels);
            try testing.expectEqualDeep(wanted[g][k].?, drawn);
        };
    }
    // Points that are not there, and one of the part itself: the box has four.
    for ([_][2]u16{ .{ 4, 0 }, .{ 8, 0 }, .{ 1, 4 }, .{ 0xFFFF, 0xFFFF } }) |points| {
        const bytes = try synthetic.build(gpa, .{ .parts = .{ &(box ++ [_]u16{ words, 1 } ++ points), null }, .instructions = .{ .font = &.{0x18} } });
        defer gpa.free(bytes);
        const font: ttf.Font = try .parse(bytes);
        try testing.expectError(error.InvalidGlyph, font.decodeGlyph(gpa, 3));
        const program = (try Program.create(gpa, font, size)).?;
        defer program.destroy(gpa);
        for ([_]glyph_mod.Hinting{ .none, .{ .program = program } }) |hinting| {
            try testing.expectEqual(0, (try glyph_mod.rasterize(gpa, font, 3, hinting, .{ .size = size })).pixels.len);
        }
    }
}
