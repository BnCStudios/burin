//! The JPEG decoder.

const std = @import("std");
const codec = @import("root.zig");
const support = @import("test_support.zig");
const fixtures = @import("jpeg_fixtures.zig");

const t = std.testing;

pub fn expectRgbaClose(actual: []const u8, expected: []const u8, max_diff: u8) !void {
    try t.expectEqual(expected.len, actual.len);
    var i: usize = 0;
    while (i < actual.len) : (i += 4) {
        try t.expectEqual(@as(u8, 255), actual[i + 3]);
        inline for (0..3) |c| {
            const a: i16 = actual[i + c];
            const b: i16 = expected[i + c];
            const diff: u16 = @intCast(@abs(a - b));
            if (diff > max_diff) {
                std.debug.print(
                    "pixel byte {d} channel {d}: got {d}, want {d} (diff {d} > {d})\n",
                    .{ i / 4, c, actual[i + c], expected[i + c], diff, max_diff },
                );
                return error.PixelMismatch;
            }
        }
    }
}

test "jpeg decodes baseline 4:4:4, 4:2:2, 4:2:0, grayscale, non-multiple-of-8, and DRI restart markers" {
    const Case = struct { fx: fixtures.Fixture, tol: u8 };
    const cases = [_]Case{
        .{ .fx = fixtures.jpeg_444_13x9, .tol = 3 },
        .{ .fx = fixtures.jpeg_422_16x8, .tol = 12 },
        .{ .fx = fixtures.jpeg_420_17x13, .tol = 16 },
        .{ .fx = fixtures.jpeg_gray_9x7, .tol = 3 },
        .{ .fx = fixtures.jpeg_dri_16x16, .tol = 3 },
    };

    for (cases) |c| {
        const fx = c.fx;
        const hdr = try codec.probeHeader(fx.jpeg);
        try t.expectEqual(codec.Format.jpeg, hdr.format);
        try t.expectEqual(fx.width, hdr.width);
        try t.expectEqual(fx.height, hdr.height);

        var surf = try codec.decodeJpeg(t.allocator, fx.jpeg, .{}, .straight);
        defer surf.deinit(t.allocator);
        surf.assertInvariants();
        try t.expectEqual(fx.width, surf.width);
        try t.expectEqual(fx.height, surf.height);
        try t.expectEqual(codec.AlphaMode.straight, surf.alpha_mode);
        try expectRgbaClose(surf.pixels, fx.ref_rgba, c.tol);
    }
}

test "jpeg decodeJpegInto zero-heap path and buffer bounds" {
    const fx = fixtures.jpeg_420_17x13;
    var out_buf: [17 * 13 * 4]u8 = undefined;
    const surf = try codec.decodeJpegInto(fx.jpeg, .{}, .straight, &out_buf);
    surf.assertInvariants();
    try t.expectEqual(fx.width, surf.width);
    try t.expectEqual(fx.height, surf.height);
    try expectRgbaClose(surf.pixels, fx.ref_rgba, 16);

    var tiny_buf: [16]u8 = undefined;
    try t.expectError(error.OutputBufferTooSmall, codec.decodeJpegInto(fx.jpeg, .{}, .straight, &tiny_buf));
}

test "jpeg rejects progressive, invalid tables, limits, corrupt restart markers, and marker floods" {
    // Progressive SOF2 rejected.
    try t.expectError(error.UnsupportedFormat, codec.decodeJpeg(t.allocator, &fixtures.jpeg_progressive_8x8, .{}, .straight));

    // Dimension and pixel limits enforced.
    try t.expectError(error.DimensionsExceedLimit, codec.decodeJpeg(t.allocator, fixtures.jpeg_420_17x13.jpeg, .{ .max_width = 16 }, .straight));
    try t.expectError(error.PixelBudgetExceeded, codec.decodeJpeg(t.allocator, fixtures.jpeg_420_17x13.jpeg, .{ .max_pixels = 100 }, .straight));
    try t.expectError(error.InputTooLarge, codec.decodeJpeg(t.allocator, fixtures.jpeg_420_17x13.jpeg, .{ .max_compressed_bytes = 100 }, .straight));

    // 16-bit DQT rejected.
    var dqt16: [137]u8 = @splat(0x01);
    @memcpy(dqt16[0..7], &[_]u8{ 0xff, 0xd8, 0xff, 0xdb, 0x00, 0x83, 0x10 });
    @memcpy(dqt16[135..137], &[_]u8{ 0xff, 0xd9 });
    try t.expectError(error.UnsupportedFormat, codec.decodeJpeg(t.allocator, &dqt16, .{}, .straight));

    // Zero quantization value rejected.
    var dqt_zero: [73]u8 = @splat(0x01);
    @memcpy(dqt_zero[0..8], &[_]u8{ 0xff, 0xd8, 0xff, 0xdb, 0x00, 0x43, 0x00, 0x00 });
    @memcpy(dqt_zero[71..73], &[_]u8{ 0xff, 0xd9 });
    try t.expectError(error.InvalidQuantTable, codec.decodeJpeg(t.allocator, &dqt_zero, .{}, .straight));

    // Oversized Huffman code-space (3 symbols of length 1 > 2 slots) rejected.
    const bad_dht = [_]u8{
        0xff, 0xd8,
        0xff, 0xc4, 0x00, 0x16, // DHT len=22 (2 + 1 + 16 + 3)
        0x00, // class=0 (DC), id=0
        0x03,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x01,
        0x02,
        0xff,
        0xd9,
    };
    try t.expectError(error.InvalidHuffmanTable, codec.decodeJpeg(t.allocator, &bad_dht, .{}, .straight));

    // Marker flood rejected by max_chunks.
    var flood: std.ArrayList(u8) = .empty;
    defer flood.deinit(t.allocator);
    try flood.appendSlice(t.allocator, &.{ 0xff, 0xd8 });
    for (0..20) |_| {
        try flood.appendSlice(t.allocator, &.{ 0xff, 0xfe, 0x00, 0x02 }); // empty COM
    }
    try flood.appendSlice(t.allocator, &.{ 0xff, 0xd9 });
    try t.expectError(error.TooManyMarkers, codec.decodeJpeg(t.allocator, flood.items, .{ .max_chunks = 8 }, .straight));

    // Corrupt restart marker (mutate first RST0 0xFF 0xD0 -> 0xFF 0xD5).
    const dri_copy = try t.allocator.dupe(u8, fixtures.jpeg_dri_16x16.jpeg);
    defer t.allocator.free(dri_copy);
    var mutated = false;
    var idx: usize = 0;
    while (idx + 1 < dri_copy.len) : (idx += 1) {
        if (dri_copy[idx] == 0xff and dri_copy[idx + 1] == 0xd0) {
            dri_copy[idx + 1] = 0xd5;
            mutated = true;
            break;
        }
    }
    try t.expect(mutated);
    try t.expectError(error.InvalidRestartMarker, codec.decodeJpeg(t.allocator, dri_copy, .{}, .straight));
}

test "jpeg truncation sweep and deterministic mutation fuzz never panic or leak" {
    const targets = [_][]const u8{
        fixtures.jpeg_420_17x13.jpeg,
        fixtures.jpeg_dri_16x16.jpeg,
    };
    for (targets) |bytes| {
        for (0..bytes.len) |cut| {
            if (codec.decodeJpeg(t.allocator, bytes[0..cut], .{
                .max_width = 64,
                .max_height = 64,
                .max_pixels = 4096,
                .max_compressed_bytes = 4096,
            }, .straight)) |*surf| {
                var owned = surf.*;
                owned.assertInvariants();
                owned.deinit(t.allocator);
            } else |_| {}
        }
    }

    var prng = std.Random.DefaultPrng.init(0x9e37_79b9_7f4a_7c15);
    const rand = prng.random();
    const work = try t.allocator.dupe(u8, fixtures.jpeg_444_13x9.jpeg);
    defer t.allocator.free(work);

    for (0..256) |_| {
        @memcpy(work, fixtures.jpeg_444_13x9.jpeg);
        const flips = rand.intRangeAtMost(usize, 1, 6);
        for (0..flips) |_| {
            const pos = rand.uintLessThan(usize, work.len);
            work[pos] ^= rand.int(u8);
        }
        if (codec.decodeJpeg(t.allocator, work, .{
            .max_width = 64,
            .max_height = 64,
            .max_pixels = 4096,
            .max_compressed_bytes = 4096,
        }, .straight)) |*surf| {
            var owned = surf.*;
            owned.assertInvariants();
            owned.deinit(t.allocator);
        } else |_| {}
    }
}

test "jpeg one component ignores its sampling factors" {
    const fx = fixtures.jpeg_gray_9x7;
    var want = try codec.decodeJpeg(t.allocator, fx.jpeg, .{}, .straight);
    defer want.deinit(t.allocator);

    const file = try t.allocator.dupe(u8, fx.jpeg);
    defer t.allocator.free(file);
    // SOF0: marker, length, precision, height, width, count, id, sampling.
    const sof = std.mem.find(u8, file, &.{ 0xff, 0xc0 }).?;
    try t.expectEqual(1, file[sof + 9]);
    try t.expectEqual(0x11, file[sof + 11]);

    for ([_]u8{ 0x12, 0x21, 0x22 }) |sampling| {
        file[sof + 11] = sampling;
        var got = try codec.decodeJpeg(t.allocator, file, .{}, .straight);
        defer got.deinit(t.allocator);
        try t.expectEqualSlices(u8, want.pixels, got.pixels);
    }
    // Factors outside 1 and 2 are still refused.
    for ([_]u8{ 0x00, 0x13, 0x41 }) |sampling| {
        file[sof + 11] = sampling;
        try t.expectError(error.UnsupportedFormat, codec.decodeJpeg(t.allocator, file, .{}, .straight));
    }
}

test "jpeg decoded pixels of every fixture match their hashes" {
    const cases = [_]struct { jpeg: []const u8, hash: *const [64]u8 }{
        .{ .jpeg = fixtures.jpeg_444_13x9.jpeg, .hash = "1755a344d7e0aca812b09559aadba3ee8e77c83b9ee360c779768fdffc5bb83c" },
        .{ .jpeg = fixtures.jpeg_422_16x8.jpeg, .hash = "2ba71b962171d7acc6f21ea0fd5c0b5b5070914746aa55eed408b758289656fa" },
        .{ .jpeg = fixtures.jpeg_420_17x13.jpeg, .hash = "466797bf53a69ab2bda150b8630d1e7fb5f41c5ec99198ebd666729761f9a1eb" },
        .{ .jpeg = fixtures.jpeg_gray_9x7.jpeg, .hash = "a6a4e61275258e904c13d2a6beba158ddfe94f227f2f65f509b97671b4837d5a" },
        .{ .jpeg = fixtures.jpeg_dri_16x16.jpeg, .hash = "c31e8370a2264b91278a204e0dcf45469889eea68a8f2d74eaa4120133b04f51" },
    };
    for (cases) |case| {
        var surf = try codec.decodeJpeg(t.allocator, case.jpeg, .{}, .straight);
        defer surf.deinit(t.allocator);
        try support.expectPixelHash(surf.pixels, case.hash);
    }
}
