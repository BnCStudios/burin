//! Ligatures and kerning from tables written by hand, in the formats that the synthetic font lacks.

const std = @import("std");
const synthetic = @import("synthetic.zig");
const shape = @import("shape.zig");
const ttf = @import("ttf.zig");
const testing = std.testing;

/// The words as a font stores them.
fn table(comptime words: []const u16) *const [words.len * 2]u8 {
    const bytes = comptime blk: {
        @setEvalBranchQuota(10_000);
        var out: [words.len * 2]u8 = undefined;
        for (words, 0..) |w, i| std.mem.writeInt(u16, out[i * 2 ..][0..2], w, .big);
        break :blk out;
    };
    return &bytes;
}

/// Lookups by themselves, with a font of five glyphs around them.
const Fixture = struct {
    bytes: []u8,
    tables: shape.Tables,

    fn init() !Fixture {
        const bytes = try synthetic.build(testing.allocator, .{ .include_kern = false });
        errdefer testing.allocator.free(bytes);
        return .{ .bytes = bytes, .tables = .init(try .parse(bytes)) };
    }

    fn deinit(self: *Fixture) void {
        testing.allocator.free(self.bytes);
    }
};

/// 1 2 3 becomes 4, 1 2 becomes 3, and 9 2 a glyph that the font does not have.
const ligature_subtable = [_]u16{
    1, 48, 2, 10, 38, // format, coverage, two sets
    2, 6, 16, // the set of 1, with two entries
    4, 3, 2, 3, 0, // 1 2 3
    3, 2, 2, 0, 0, 0, // 1 2
    1, 4, 99, 2, 2, // the set of 9
    2, 2, 1, 1, 0, 9, 9, 1, // coverage by ranges
};

test "the first ligature of a set that fits is taken" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    // By itself, and through an extension lookup.
    const direct = comptime table(&([_]u16{ 4, 0, 1, 8 } ++ ligature_subtable));
    const extended = comptime table(&([_]u16{ 7, 0, 1, 8, 1, 4, 0, 8 } ++ ligature_subtable));
    for ([_][]const u8{ direct, extended }) |lookup| {
        tables.ligatures[0] = lookup;
        const Ligature = shape.Tables.Ligature;
        try testing.expectEqual(Ligature{ .glyph = 4, .components = 3 }, tables.ligature(&.{ 1, 2, 3, 1 }));
        try testing.expectEqual(Ligature{ .glyph = 3, .components = 2 }, tables.ligature(&.{ 1, 2, 1 }));
        try testing.expectEqual(Ligature{ .glyph = 3, .components = 2 }, tables.ligature(&.{ 1, 2 }));
        for ([_][]const u16{ &.{1}, &.{ 1, 3 }, &.{ 2, 2 }, &.{ 9, 2 }, &.{ 5, 2 }, &.{} }) |glyphs| {
            try testing.expectEqual(null, tables.ligature(glyphs));
        }
        for ([_]u16{ 0, 1, 2, 8, 9, 10 }) |glyph| try testing.expectEqual(glyph == 1 or glyph == 9, tables.startsLigature(glyph));
        var all = tables.ligatureGlyphs();
        for ([_]u16{ 4, 3, 99 }) |glyph| try testing.expectEqual(glyph, all.next());
        try testing.expectEqual(null, all.next());
    }
}

test "lookups are tried in their order" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    const other = table(&.{ 4, 0, 1, 8, 1, 18, 1, 8, 1, 4, 2, 2, 2, 1, 1, 1 });
    tables.ligatures[0] = other;
    tables.ligatures[1] = table(&([_]u16{ 4, 0, 1, 8 } ++ ligature_subtable));
    try testing.expectEqual(2, tables.ligature(&.{ 1, 2, 3 }).?.glyph);
    // What an empty lookup hides is not reached.
    tables.ligatures[0] = &.{};
    try testing.expectEqual(null, tables.ligature(&.{ 1, 2, 3 }));
}

/// Pairs of classes. The value of the first glyph has two placements before
/// its advance, and the second glyph has a value, too.
const class_subtable = [_]u16{
    2, 48, 0x0007, 0x0004, 58, 70, 2, 2,
    0xFFFF, 0xFFFE, 7, 0xFFFF, 0xFFFF, 0xFFFE, 11, 0xFFFF, // of class 0
    0xFFFF, 0xFFFE, 13, 0xFFFF, 0xFFFF, 0xFFFE, @bitCast(@as(i16, -17)), 0xFFFF, // of class 1
    2, 1, 5, 9, 0, // coverage: 5 to 9
    1, 5, 3, 0, 1, 1, // 6 and 7 are of class 1
    2, 2, 20, 22, 1, 30, 30, 1, // 20 to 22 and 30 are of class 1
};

test "kerning by classes of glyphs" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    tables.has_kerning = true;
    const direct = comptime table(&([_]u16{ 2, 0, 1, 8 } ++ class_subtable));
    const extended = comptime table(&([_]u16{ 9, 0, 1, 8, 1, 2, 0, 8 } ++ class_subtable));
    for ([_][]const u8{ direct, extended }) |lookup| {
        tables.kerning[0] = lookup;
        const cases = [_][3]i32{
            .{ 5, 1, 7 },      .{ 5, 21, 11 }, .{ 6, 1, 13 },  .{ 6, 20, -17 }, .{ 6, 22, -17 }, .{ 7, 30, -17 },
            .{ 7, 23, 13 },    .{ 7, 29, 13 }, .{ 8, 30, 11 }, .{ 9, 1, 7 },    .{ 4, 21, 0 },   .{ 10, 21, 0 },
            .{ 0xFFFF, 1, 0 },
        };
        for (cases) |c| {
            errdefer std.debug.print("{d} before {d}\n", .{ c[0], c[1] });
            try testing.expectEqual(c[2], tables.kern(@intCast(c[0]), @intCast(c[1])));
        }
    }
    // The lookups add up, but only one subtable of each counts.
    tables.kerning[1] = direct;
    try testing.expectEqual(-34, tables.kern(6, 20));
    tables.kerning[1] = table(&([_]u16{ 2, 0, 2, 10, 10 } ++ class_subtable));
    try testing.expectEqual(-34, tables.kern(6, 20));
}

test "kerning by classes that would need more than 32 bits is left out" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    tables.has_kerning = true;
    // The classes of glyph 1 and of glyph 2. On 32-bit targets the place of the first pair does not
    // fit into a word, and that of the second would be the start of the table's records.
    inline for (.{ .{ 0x8001, 0 }, .{ 0x8000, 0x8000 } }) |classes| {
        tables.kerning[0] = comptime table(&.{
            2, 0, 1, 8, // the lookup
            2, 16, 0x0004, 0, 22, 30, 0x8002, 0xFFFF, // no records follow
            1, 1, 1, // coverage: 1
            1, 1, 1, classes[0], // the class of 1
            1, 2, 1, classes[1], // the class of 2
        });
        try testing.expectEqual(0, tables.kern(1, 2));
    }
}

test "a record of kerning by classes that is cut off is left out" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    tables.has_kerning = true;
    // Each glyph has an advance. The pair is the last in the table, 80 bytes after the first record.
    const head = [_]u16{ 2, 0, 1, 8, 2, 16, 0x0004, 0x0004, 22, 30, 2, 20, 1, 1, 1, 1, 1, 1, 1, 1, 9, 0 };
    var bytes: [8 + 16 + 80 + 4]u8 = @splat(0);
    for (head, 0..) |w, i| std.mem.writeInt(u16, bytes[i * 2 ..][0..2], w, .big);
    bytes[bytes.len - 3] = 50;
    tables.kerning[0] = &bytes;
    try testing.expectEqual(50, tables.kern(1, 2));
    for (1..5) |missing| {
        tables.kerning[0] = bytes[0 .. bytes.len - missing];
        try testing.expectEqual(0, tables.kern(1, 2));
    }
}

test "kerning by single glyphs is found among many" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const tables = &fixture.tables;
    tables.has_kerning = true;
    const count = 100;
    // The pairs of glyph 3: each third glyph from 10, moved by its number.
    const lookup = comptime blk: {
        @setEvalBranchQuota(10_000);
        const head = [_]u16{ 2, 0, 1, 8, 1, 12, 4, 0, 1, 18, 1, 1, 3, count };
        var words: [head.len + count * 2]u16 = undefined;
        words[0..head.len].* = head;
        for (0..count) |i| words[head.len + i * 2 ..][0..2].* = .{ 10 + 3 * i, i + 1 };
        const done = words;
        break :blk table(&done);
    };
    tables.kerning[0] = lookup;
    for (0..count) |i| {
        const right: u16 = @intCast(10 + 3 * i);
        try testing.expectEqual(@as(i32, @intCast(i + 1)), tables.kern(3, right));
        try testing.expectEqual(0, tables.kern(3, right + 1));
        try testing.expectEqual(0, tables.kern(4, right));
    }
}

test "the older kern table adds, overrides and leaves out what is not for lines" {
    const bytes = try synthetic.build(testing.allocator, .{});
    defer testing.allocator.free(bytes);
    var font: ttf.Font = try .parse(bytes);
    const part = struct {
        /// One subtable with the pair 1 2.
        fn of(comptime coverage: u16, comptime value: i16) [10]u16 {
            return .{ 0, 20, coverage, 1, 6, 0, 0, 1, 2, @bitCast(value) };
        }
    }.of;
    const cases = comptime .{
        .{ -7, .{ part(1, 3), part(1, -10) } },
        .{ -10, .{ part(1, 3), part(9, -10) } },
        .{ 0, .{ part(1, 3), part(9, 0) } }, // replaced by nothing
        .{ 3, .{ part(1, 3), [_]u16{ 0, 20, 9, 1, 6, 0, 0, 1, 3, 0 } } }, // not the pair 1 2
        .{ 3, .{ part(1, 3), part(3, -10) } }, // a least distance
        .{ 3, .{ part(1, 3), part(5, -10) } }, // across the line
        .{ 3, .{ part(1, 3), part(0, -10) } }, // for columns
        .{ 3, .{ part(1, 3), part(0x201, -10) } }, // another format
        .{ -32768, .{ part(1, -32768), part(1, -1) } },
    };
    inline for (cases) |c| {
        font.kern = comptime table(&([_]u16{ 0, 2 } ++ c[1][0] ++ c[1][1]));
        try testing.expectEqual(c[0], font.kerning(1, 2));
        try testing.expectEqual(0, font.kerning(2, 1));
    }
}

test "ligature tables that repeat themselves are not read without end" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    // 65535 sets that are all the same one of 65535 entries, which are all the same.
    const sets = 0xFFFF;
    const start = 8 + 6 + 2 * sets;
    const bytes = try testing.allocator.alloc(u8, start + 2 + 2 * sets + 2);
    defer testing.allocator.free(bytes);
    const words = std.mem.bytesAsSlice(u16, bytes);
    @memset(words, std.mem.nativeToBig(u16, 2));
    for ([_]u16{ 4, 0, 1, 8, 1, 6, sets }, 0..) |w, i| words[i] = std.mem.nativeToBig(u16, w);
    // Offsets are too small to leave the array of sets, so sets lie within it.
    for (words[7..][0..sets]) |*w| w.* = std.mem.nativeToBig(u16, 0xFFFF);
    fixture.tables.ligatures[0] = bytes;
    var all = fixture.tables.ligatureGlyphs();
    var count: usize = 0;
    while (all.next()) |_| {
        count += 1;
        if (count > 1 << 22) return error.TestUnexpectedResult;
    }
    try testing.expect(count > 0);
}
