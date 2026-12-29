//! Font stack masks of a real font: checked against independent sampling and the pixel grid, then
//! pinned by hashes, which must be the same in every build mode and on every target.

const std = @import("std");
const font_stack = @import("font_stack");
const testing = std.testing;
const gpa = std.testing.allocator;
const Library = font_stack.Library;
const Mask = font_stack.Mask;

const dejavu = @embedFile("fixtures/DejaVuSansMono.ttf");
const letters = "!\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~\u{C5}\u{E9}\u{F1}\u{DF}\u{3A9}\u{3B1}\u{3BB}\u{416}\u{44F}\u{2588}";
const sizes = [_]f32{ 9, 13, 16.5, 24, 61 };

const Look = enum { plain, automatic, whole, instructed, bold, oblique };

/// Draws the letters in one look.
const Artist = struct {
    look: Look,
    bytes: []u8,
    library: Library,
    font: font_stack.ttf.Font,

    fn init(look: Look) !Artist {
        const bytes = try gpa.dupe(u8, dejavu);
        errdefer gpa.free(bytes);
        // Without its instructions the automatic hinter fits the font to whole pixels.
        if (look == .whole) for ([_]*const [4]u8{ "fpgm", "prep" }) |tag| {
            const at = std.mem.indexOf(u8, bytes[0..1024], tag).?;
            bytes[at] = 'x';
        };
        var library: Library = .init(gpa, .{});
        errdefer library.deinit();
        try library.addBytes(bytes);
        return .{ .look = look, .bytes = bytes, .library = library, .font = try .parse(bytes) };
    }

    fn deinit(self: *Artist) void {
        self.library.deinit();
        gpa.free(self.bytes);
    }

    /// Valid until the next call.
    fn draw(self: *Artist, c: u21, size: f32, offset: u2) !Mask {
        const glyph = self.font.glyphIndex(c);
        try testing.expect(glyph != 0);
        if (self.look == .plain) {
            self.library.large.deinit(gpa);
            self.library.large = try font_stack.glyph.rasterize(gpa, self.font, glyph, .none, .{ .size = size, .offset = offset });
            return self.library.large;
        }
        return (try self.library.mask(.{
            .face = 0,
            .bold = self.look == .bold,
            .oblique = self.look == .oblique,
            .whole = self.look == .whole or self.look == .instructed,
        }, glyph, size, offset)).*;
    }
};

const samples = 16;

/// How much of a pixel lies in the outline, by asking 256 points of it whether the lines around
/// them wind. It shares nothing with the module but the reading of the outline.
fn sampled(arena: std.mem.Allocator, font: font_stack.ttf.Font, c: u21, size: f32, mask: Mask) ![]const f32 {
    const outline = try font.decodeGlyph(arena, font.glyphIndex(c));
    const scale: f64 = @as(f64, size) / @as(f64, @floatFromInt(font.head.units_per_em));
    var lines: std.ArrayList([4]f64) = .empty;
    var first: usize = 0;
    for (outline.contour_ends) |end| {
        const points = outline.points[first .. @as(usize, end) + 1];
        first = @as(usize, end) + 1;
        // Between two control points lies a point of the curve.
        var full: std.ArrayList(struct { x: f64, y: f64, on: bool }) = .empty;
        for (points, 0..) |p, i| {
            const before = points[(i + points.len - 1) % points.len];
            const x = p.x * scale;
            const y = -p.y * scale;
            if (!p.on_curve and !before.on_curve) try full.append(arena, .{ .x = (x + before.x * scale) / 2, .y = (y - before.y * scale) / 2, .on = true });
            try full.append(arena, .{ .x = x, .y = y, .on = p.on_curve });
        }
        const all = full.items;
        for (all, 0..) |p, i| {
            const next = all[(i + 1) % all.len];
            if (p.on) {
                if (next.on) try lines.append(arena, .{ p.x, p.y, next.x, next.y });
                continue;
            }
            const from = all[(i + all.len - 1) % all.len];
            var x = from.x;
            var y = from.y;
            for (1..33) |step| {
                const t = @as(f64, @floatFromInt(step)) / 32;
                const s = 1 - t;
                const to_x = s * s * from.x + 2 * s * t * p.x + t * t * next.x;
                const to_y = s * s * from.y + 2 * s * t * p.y + t * t * next.y;
                try lines.append(arena, .{ x, y, to_x, to_y });
                x = to_x;
                y = to_y;
            }
        }
    }
    const out = try arena.alloc(f32, mask.pixels.len);
    @memset(out, 0);
    const winding = try arena.alloc(i32, mask.width * samples + 1);
    for (0..mask.height * samples) |row| {
        const y = @as(f64, @floatFromInt(mask.y)) + (@as(f64, @floatFromInt(row)) + 0.5) / samples;
        @memset(winding, 0);
        for (lines.items) |l| {
            if ((l[1] <= y) == (l[3] <= y)) continue;
            const x = l[0] + (l[2] - l[0]) * (y - l[1]) / (l[3] - l[1]);
            const place = (x - @as(f64, @floatFromInt(mask.x))) * samples - 0.5;
            const column: usize = @intFromFloat(std.math.clamp(@ceil(place), 0, @as(f64, @floatFromInt(winding.len - 1))));
            winding[column] += if (l[1] < l[3]) 1 else -1;
        }
        var sum: i32 = 0;
        for (winding[0 .. winding.len - 1], 0..) |w, column| {
            sum += w;
            if (sum != 0) out[row / samples * mask.width + column / samples] += 255.0 / @as(f32, samples * samples);
        }
    }
    return out;
}

// Skia moves the ends of edges to quarters of a pixel and draws curves as a few lines, so single
// pixels may be off by an eighth for each edge in them, or a quarter for a curve, but not in the mean.
test "unhinted glyphs cover what their outlines do" {
    var artist: Artist = try .init(.plain);
    defer artist.deinit();
    for (sizes) |size| {
        var total: f32 = 0;
        var count: f32 = 0;
        var ink: [2]f32 = .{ 0, 0 };
        var text = (try std.unicode.Utf8View.init(letters)).iterator();
        while (text.nextCodepoint()) |c| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const mask = try artist.draw(c, size, 0);
            try testing.expect(mask.pixels.len > 0);
            const outline = try artist.font.decodeGlyph(arena.allocator(), artist.font.glyphIndex(c));
            const straight = for (outline.points) |p| {
                if (!p.on_curve) break false;
            } else true;
            var worst: f32 = 0;
            for (mask.pixels, try sampled(arena.allocator(), artist.font, c, size, mask)) |got, want| {
                const off = @as(f32, @floatFromInt(got)) - want;
                worst = @max(worst, @abs(off));
                total += @abs(off);
                ink[0] += want;
                ink[1] += off;
            }
            count += @floatFromInt(mask.pixels.len);
            errdefer std.debug.print("U+{X} at {d} is off by {d}\n", .{ c, size, worst });
            try testing.expect(worst <= @as(f32, if (straight) 64 else 88));
        }
        errdefer std.debug.print("at {d}: {d} of 255 in the mean, {d} of all\n", .{ size, total / count, ink[1] / ink[0] });
        try testing.expect(total / count <= 5.5);
        try testing.expect(@abs(ink[1]) <= 0.01 * ink[0]);
    }
}

test "hinting puts flat letters on whole rows" {
    for ([_]Look{ .automatic, .whole, .instructed }) |look| {
        var artist: Artist = try .init(look);
        defer artist.deinit();
        for (8..41) |size| for ("EHITLZ") |c| {
            errdefer std.debug.print("{t} {c} at {d}\n", .{ look, c, size });
            const mask = try artist.draw(c, @floatFromInt(size), 0);
            // It stands on the line, and its height is nearly that of the design.
            try testing.expectEqual(0, mask.y + @as(i32, @intCast(mask.height)));
            const cap = 1493.0 / 2048.0 * @as(f32, @floatFromInt(size));
            try testing.expect(@abs(@as(f32, @floatFromInt(mask.height)) - cap) < 1.25);
            // The rows at both ends are full where the letter is.
            for ([_]usize{ 0, mask.height - 1 }) |row| {
                const pixels = mask.pixels[row * mask.width ..][0..mask.width];
                try testing.expect(std.mem.max(u8, pixels) >= 128);
                // Strokes of small letters are thinner than a pixel.
                if (c == 'E' or c == 'Z') try testing.expect(pixels[mask.width / 2] >= @as(u8, if (size < 12) 192 else 255));
            }
            for (0..mask.width) |x| {
                // No column has a faint first row above a full second one.
                const top = mask.pixels[x];
                if (mask.height > 1 and c == 'H') try testing.expect(@abs(@as(i32, top) - mask.pixels[mask.width + x]) <= 1);
            }
        };
    }
}

/// The sum of the coverage in pixels, and its middle across.
fn weigh(mask: Mask) struct { sum: f64, middle: f64 } {
    var sum: f64 = 0;
    var moment: f64 = 0;
    for (0..mask.height) |y| for (0..mask.width) |x| {
        const v: f64 = @floatFromInt(mask.pixels[y * mask.width + x]);
        sum += v;
        moment += v * (@as(f64, @floatFromInt(mask.x + @as(i32, @intCast(x)))) + 0.5);
    };
    return .{ .sum = sum / 255, .middle = moment / sum };
}

test "thickened and slanted glyphs differ from the plain ones as they should" {
    var plain: Artist = try .init(.plain);
    defer plain.deinit();
    var bold: Artist = try .init(.bold);
    defer bold.deinit();
    var oblique: Artist = try .init(.oblique);
    defer oblique.deinit();
    for ("HIl|") |c| {
        const thin = try plain.draw(c, 40, 0);
        const all = weigh(thin);
        const slanted = try oblique.draw(c, 40, 0);
        const moved = weigh(slanted);
        // Slanting moves the ink and keeps its amount.
        try testing.expectApproxEqRel(all.sum, moved.sum, 0.02);
        const middle_y = -(@as(f64, @floatFromInt(thin.y)) + @as(f64, @floatFromInt(thin.height)) / 2);
        try testing.expectApproxEqAbs(all.middle + middle_y / 4, moved.middle, 0.6);
        const thick = try bold.draw(c, 40, 0);
        try testing.expect(weigh(thick).sum > all.sum * 1.15);
    }
    // A quarter of a pixel to the right.
    for (1..4) |offset| {
        const still = try plain.draw('o', 24, 0);
        const at = weigh(still);
        const right = try plain.draw('o', 24, @intCast(offset));
        const now = weigh(right);
        try testing.expectApproxEqAbs(at.middle + @as(f64, @floatFromInt(offset)) / 4, now.middle, 0.02);
        try testing.expectApproxEqRel(at.sum, now.sum, 0.01);
    }
}

test "the masks are the same in every build and on every target" {
    const pinned = [_]struct { Look, []const u8 }{
        .{ .plain, "31009ae28fdd43393f99fdd0ed4f6f5e82b20b7415db0ca84d9d4b787f653b74" },
        .{ .automatic, "6190c56c4c46f4a81610002f510c14f29a148f398d68551d11363921536a5f9c" },
        .{ .whole, "53beb7b52b5d4df87012dacae45fe168b4f1d8d940bd8c0cf301ad26764f5333" },
        .{ .instructed, "9f01361d90e8e43aef4cca8da85ceb05db4a031460ba93aa7368eec57f463413" },
        .{ .bold, "d09d7d4b976f7005af70982fe01677a41cbce8e37ba649d8d39dd29e059ae358" },
        .{ .oblique, "df9cf3f8eb7f2dbb6360685e2c5a8edddf3591cdd5b82dfeab844ccf2f4dde67" },
    };
    var failed = false;
    for (pinned) |p| {
        var artist: Artist = try .init(p[0]);
        defer artist.deinit();
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        for (sizes) |size| {
            var text = (try std.unicode.Utf8View.init(letters)).iterator();
            while (text.nextCodepoint()) |c| for ([_]u2{ 0, 3 }) |offset| {
                const mask = try artist.draw(c, size, offset);
                var head: [16]u8 = undefined;
                std.mem.writeInt(i32, head[0..4], mask.x, .little);
                std.mem.writeInt(i32, head[4..8], mask.y, .little);
                std.mem.writeInt(u32, head[8..12], mask.width, .little);
                std.mem.writeInt(u32, head[12..16], mask.height, .little);
                hash.update(&head);
                hash.update(mask.pixels);
            };
        }
        const got = std.fmt.bytesToHex(hash.finalResult(), .lower);
        if (std.mem.eql(u8, p[1], &got)) continue;
        std.debug.print("{t}: {s}\n", .{ p[0], got });
        failed = true;
    }
    try testing.expect(!failed);
}

test "a line of mixed text is placed as its font says" {
    var library: Library = .init(gpa, .{});
    defer library.deinit();
    try library.addBytes(dejavu);
    const font: font_stack.ttf.Font = try .parse(dejavu);
    const choice = try library.select("DejaVu Sans Mono", 400, false);
    for ([_]bool{ false, true }) |rtl| {
        const text = "f(\u{3BB})";
        var glyphs = library.shaper(choice, 20, text);
        glyphs.rtl = rtl;
        // Brackets face the other way in text from right to left.
        const shown: [4]u21 = if (rtl) .{ 'f', ')', 0x3BB, '(' } else .{ 'f', '(', 0x3BB, ')' };
        for (shown, 0..) |c, i| {
            const g = (try glyphs.next()).?;
            try testing.expectEqual(font.glyphIndex(c), g.glyph);
            // Every letter of this font is 1233 of 2048 units wide.
            try testing.expectApproxEqAbs(1233.0 / 2048.0 * 20.0 * @as(f32, @floatFromInt(i)), g.x, 0.01);
        }
        try testing.expectEqual(null, try glyphs.next());
    }
}

test "a damaged font draws something or nothing" {
    const bytes = try gpa.dupe(u8, dejavu);
    defer gpa.free(bytes);
    const font: font_stack.ttf.Font = try .parse(dejavu);
    var random: std.Random.DefaultPrng = .init(0x5EED);
    const r = random.random();
    const tags = [_]*const [4]u8{ "head", "maxp", "hhea", "hmtx", "loca", "cmap", "cvt ", "fpgm", "prep", "GSUB", "GPOS", "glyf" };
    for (0..300) |round| {
        const tag = tags[round % tags.len];
        errdefer std.debug.print("round {d}, {s}\n", .{ round, tag });
        const table = if (round % tags.len == tags.len - 1) try font.glyphRange(font.glyphIndex('g')) else font.lookupTable(tag.*).?;
        const start = @intFromPtr(table.ptr) - @intFromPtr(font.data.ptr);
        var changed: [4]usize = undefined;
        for (&changed) |*at| {
            at.* = start + r.uintLessThan(usize, @min(table.len, @as(usize, if (r.boolean()) 64 else 4096)));
            bytes[at.*] = r.int(u8);
        }
        defer for (changed) |at| {
            bytes[at] = dejavu[at];
        };
        var library: Library = .init(gpa, .{});
        defer library.deinit();
        try library.addBytes(bytes);
        for ([_]bool{ false, true }) |whole| {
            const choice = try library.select("DejaVu Sans Mono", 400, false);
            var glyphs = library.shaper(choice, 14, "g(fi\u{E9}");
            while (try glyphs.next()) |g| {
                var use = g.use;
                use.whole = whole;
                _ = try library.advance(use, g.glyph, 14);
                const mask = try library.mask(use, g.glyph, 14, 0);
                try testing.expectEqual(@as(usize, mask.width) * mask.height, mask.pixels.len);
            }
        }
    }
}
