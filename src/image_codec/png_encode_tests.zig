//! The PNG encoder.

const std = @import("std");
const codec = @import("root.zig");

const testing = std.testing;

fn take(rest: *[]const u8, n: usize) []const u8 {
    defer rest.* = rest.*[n..];
    return rest.*[0..n];
}

/// The data of the next chunk, whose checksum is worked out byte by byte.
fn chunk(rest: *[]const u8, name: []const u8) ![]const u8 {
    const len = std.mem.readInt(u32, take(rest, 4)[0..4], .big);
    const covered = take(rest, 4 + len);
    try testing.expectEqualStrings(name, covered[0..4]);
    try testing.expectEqual(std.hash.Crc32.hash(covered), std.mem.readInt(u32, take(rest, 4)[0..4], .big));
    return covered[4..];
}

fn expectPicture(width: u32, height: u32) !void {
    const gpa = testing.allocator;
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(width);
    random.random().bytes(pixels);
    // Checksums overflow first where every byte is large.
    if (width % 2 == 0) @memset(pixels, 0xff);
    const file = try codec.encodePng(gpa, width, height, pixels);
    defer gpa.free(file);

    var rest: []const u8 = file;
    try testing.expectEqualStrings("\x89PNG\r\n\x1a\n", take(&rest, 8));
    const header = try chunk(&rest, "IHDR");
    try testing.expectEqual(width, std.mem.readInt(u32, header[0..4], .big));
    try testing.expectEqual(height, std.mem.readInt(u32, header[4..8], .big));
    try testing.expectEqualSlices(u8, &.{ 8, 6, 0, 0, 0 }, header[8..]);

    var zlib = try chunk(&rest, "IDAT");
    try testing.expectEqualSlices(u8, &.{ 0x78, 0x01 }, take(&zlib, 2));
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);
    while (true) {
        const final = take(&zlib, 1)[0];
        const len = std.mem.readInt(u16, take(&zlib, 2)[0..2], .little);
        try testing.expectEqual(~len, std.mem.readInt(u16, take(&zlib, 2)[0..2], .little));
        try raw.appendSlice(gpa, take(&zlib, len));
        if (final == 1) break;
        // Only the last block may be short.
        try testing.expectEqual(65535, len);
    }
    var s1: u32 = 1;
    var s2: u32 = 0;
    for (raw.items) |byte| {
        s1 = (s1 + byte) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    try testing.expectEqual(s2 << 16 | s1, std.mem.readInt(u32, take(&zlib, 4)[0..4], .big));
    try testing.expectEqual(0, zlib.len);

    const row = @as(usize, width) * 4;
    try testing.expectEqual((row + 1) * height, raw.items.len);
    for (0..height) |y| {
        const line = raw.items[y * (row + 1) ..][0 .. row + 1];
        try testing.expectEqual(0, line[0]);
        try testing.expectEqualSlices(u8, pixels[y * row ..][0..row], line[1..]);
    }
    try testing.expectEqual(0, (try chunk(&rest, "IEND")).len);
    try testing.expectEqual(0, rest.len);
}

test "a PNG holds every pixel, its blocks and its checksums" {
    try expectPicture(1, 1);
    try expectPicture(3, 5);
    // One block exactly full, then one row more.
    try expectPicture(321, 51);
    try expectPicture(321, 52);
    try expectPicture(320, 240);
    // A row that is longer than a block.
    try expectPicture(4096, 9);
}

test "a PNG that cannot be made leaves nothing behind" {
    const pixels: [16]u8 = @splat(7);
    try testing.expectError(error.InvalidDimensions, codec.encodePng(testing.allocator, 0, 1, &pixels));
    try testing.expectError(error.InvalidDimensions, codec.encodePng(testing.allocator, 16385, 1, &pixels));
    try testing.expectError(error.BufferTooSmall, codec.encodePng(testing.allocator, 5, 1, &pixels));
    try testing.expectError(error.OutOfMemory, codec.encodePng(testing.failing_allocator, 2, 2, &pixels));
}

fn expectRoundTrip(width: u32, height: u32) !void {
    const gpa = testing.allocator;
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(@as(u64, width) << 32 | height);
    random.random().bytes(pixels);

    const file = try codec.encodePng(gpa, width, height, pixels);
    defer gpa.free(file);
    try testing.expectEqual(try codec.encodedPngLen(width, height), file.len);

    var surf = try codec.decodePng(gpa, file, .{ .max_width = 16384, .max_height = 16384 }, .straight);
    defer surf.deinit(gpa);
    try testing.expectEqual(width, surf.width);
    try testing.expectEqual(height, surf.height);
    try testing.expectEqualSlices(u8, pixels, surf.pixels);

    const out = try gpa.alloc(u8, file.len + 3);
    defer gpa.free(out);
    @memset(out, 0xa5);
    const into = try codec.encodePngInto(out, width, height, pixels);
    try testing.expectEqualSlices(u8, file, into);
    try testing.expectEqualSlices(u8, &.{ 0xa5, 0xa5, 0xa5 }, out[file.len..]);
}

test "a PNG that was encoded decodes to the same pixels" {
    try expectRoundTrip(1, 1);
    try expectRoundTrip(7, 3);
    try expectRoundTrip(1, 300);
    try expectRoundTrip(300, 1);
    // Just under, at and over one stored block.
    try expectRoundTrip(321, 51);
    try expectRoundTrip(321, 52);
    // Several blocks.
    try expectRoundTrip(512, 130);
    // The widest and the tallest.
    try expectRoundTrip(16384, 1);
    try expectRoundTrip(1, 16384);
}

test "the encoder checks sizes and buffers before it writes" {
    const pixels: [16]u8 = @splat(7);
    var out: [256]u8 = @splat(0xa5);
    const max = std.math.maxInt(u32);
    for ([_][2]u32{ .{ 0, 1 }, .{ 1, 0 }, .{ 16385, 1 }, .{ 1, 16385 }, .{ max, max }, .{ 16384, 16384 }, .{ 8192, 4097 } }) |size| {
        try testing.expectError(error.InvalidDimensions, codec.encodedPngLen(size[0], size[1]));
        try testing.expectError(error.InvalidDimensions, codec.encodePng(testing.failing_allocator, size[0], size[1], &pixels));
        try testing.expectError(error.InvalidDimensions, codec.encodePngInto(&out, size[0], size[1], &pixels));
    }
    // The pixel budget is inclusive.
    _ = try codec.encodedPngLen(8192, 4096);
    try testing.expectError(error.BufferTooSmall, codec.encodePng(testing.failing_allocator, 8192, 4096, &pixels));

    try testing.expectError(error.BufferTooSmall, codec.encodePngInto(&out, 2, 3, &pixels));
    const need = try codec.encodedPngLen(2, 2);
    try testing.expectError(error.OutputBufferTooSmall, codec.encodePngInto(out[0 .. need - 1], 2, 2, &pixels));
    for (out) |byte| try testing.expectEqual(0xa5, byte);
    try testing.expectEqual(need, (try codec.encodePngInto(out[0..need], 2, 2, &pixels)).len);
}

test "encodePngInto refuses an output that overlaps the pixels" {
    const len = try codec.encodedPngLen(4, 4);
    var memory: [512]u8 = undefined;
    for (&memory, 0..) |*byte, i| byte.* = @truncate(i *% 37);
    const before = memory;
    const pixel_len = 4 * 4 * 4;

    // Pixels inside the output, across its start and across its end.
    for ([_]usize{ 100, 101, 100 + len - pixel_len, 100 + len - 1, 100 - pixel_len + 1 }) |at| {
        try testing.expectError(error.BuffersOverlap, codec.encodePngInto(memory[100..], 4, 4, memory[at..][0..pixel_len]));
        try testing.expectEqualSlices(u8, &before, &memory);
    }
    // Touching on either side is not overlapping, and neither is a part of
    // `out` or of `pixels` that is not used.
    _ = try codec.encodePngInto(memory[pixel_len..], 4, 4, memory[0..pixel_len]);
    _ = try codec.encodePngInto(memory[0..], 4, 4, memory[len..][0..pixel_len]);
    _ = try codec.encodePngInto(memory[pixel_len..], 4, 4, memory[0 .. pixel_len + 9]);
}
