//! Builds PNG files for the tests, with its own checksums, filters and zlib
//! framing, and holds the fixtures that more than one test file uses.

const std = @import("std");
const png = @import("png.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;

pub fn appendChunk(list: *std.ArrayList(u8), allocator: Allocator, chunk_type: *const [4]u8, data: []const u8) !void {
    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @intCast(data.len), .big);
    try list.appendSlice(allocator, &len_buf);
    try list.appendSlice(allocator, chunk_type);
    try list.appendSlice(allocator, data);

    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(data);
    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc.final(), .big);
    try list.appendSlice(allocator, &crc_buf);
}

pub fn zlibStored(allocator: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, &.{ 0x78, 0x01 });

    var offset: usize = 0;
    while (true) {
        const remaining = raw.len - offset;
        const block_len: usize = @min(remaining, 65535);
        const is_final: u8 = if (offset + block_len >= raw.len) 1 else 0;
        try out.append(allocator, is_final);
        var hdr: [4]u8 = undefined;
        const len16: u16 = @intCast(block_len);
        std.mem.writeInt(u16, hdr[0..2], len16, .little);
        std.mem.writeInt(u16, hdr[2..4], ~len16, .little);
        try out.appendSlice(allocator, &hdr);
        try out.appendSlice(allocator, raw[offset .. offset + block_len]);
        offset += block_len;
        if (is_final == 1) break;
    }

    var adler_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_buf, std.hash.Adler32.hash(raw), .big);
    try out.appendSlice(allocator, &adler_buf);

    return out.toOwnedSlice(allocator);
}

pub const PngSpec = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: u8,
    interlace: u8 = 0,
    plte: ?[]const u8 = null,
    trns: ?[]const u8 = null,
    ancillary: ?struct { tag: *const [4]u8, data: []const u8 } = null,
    split_idat: bool = false,
};

/// A PNG around a zlib stream that the caller made.
pub fn buildPngZlib(allocator: Allocator, spec: PngSpec, zdata: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &png.png_signature);

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], spec.width, .big);
    std.mem.writeInt(u32, ihdr[4..8], spec.height, .big);
    ihdr[8] = spec.bit_depth;
    ihdr[9] = spec.color_type;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = spec.interlace;
    try appendChunk(&out, allocator, "IHDR", &ihdr);

    if (spec.ancillary) |anc| {
        try appendChunk(&out, allocator, anc.tag, anc.data);
    }
    if (spec.plte) |p| {
        try appendChunk(&out, allocator, "PLTE", p);
    }
    if (spec.trns) |tr| {
        try appendChunk(&out, allocator, "tRNS", tr);
    }

    if (spec.split_idat and zdata.len >= 4) {
        const mid = zdata.len / 2;
        try appendChunk(&out, allocator, "IDAT", zdata[0..mid]);
        try appendChunk(&out, allocator, "IDAT", zdata[mid..]);
    } else {
        try appendChunk(&out, allocator, "IDAT", zdata);
    }

    try appendChunk(&out, allocator, "IEND", &.{});
    return out.toOwnedSlice(allocator);
}

pub fn buildPng(allocator: Allocator, spec: PngSpec, raw_scanlines: []const u8) ![]u8 {
    const zdata = try zlibStored(allocator, raw_scanlines);
    defer allocator.free(zdata);
    return buildPngZlib(allocator, spec, zdata);
}

pub fn paeth(a: u8, b: u8, c: u8) u8 {
    const ai: i32 = a;
    const bi: i32 = b;
    const ci: i32 = c;
    const p: i32 = ai + bi - ci;
    const pa: u32 = @abs(p - ai);
    const pb: u32 = @abs(p - bi);
    const pc: u32 = @abs(p - ci);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Filters packed rows of `row_bytes`, taking the filter of row `y` from
/// `filters[y % filters.len]`. `bpp` is the filter distance in bytes.
pub fn filterPacked(
    allocator: Allocator,
    packed_rows: []const u8,
    row_bytes: usize,
    height: usize,
    bpp: usize,
    filters: []const u8,
) ![]u8 {
    const out = try allocator.alloc(u8, height * (row_bytes + 1));
    for (0..height) |y| {
        const filter_type = filters[y % filters.len];
        const row = packed_rows[y * row_bytes .. (y + 1) * row_bytes];
        const prev: ?[]const u8 = if (y == 0) null else packed_rows[(y - 1) * row_bytes .. y * row_bytes];
        const dst = out[y * (row_bytes + 1) .. (y + 1) * (row_bytes + 1)];
        dst[0] = filter_type;
        for (0..row_bytes) |x| {
            const left: u8 = if (x >= bpp) row[x - bpp] else 0;
            const up: u8 = if (prev) |p| p[x] else 0;
            const up_left: u8 = if (prev) |p| (if (x >= bpp) p[x - bpp] else 0) else 0;
            dst[1 + x] = switch (filter_type) {
                0 => row[x],
                1 => row[x] -% left,
                2 => row[x] -% up,
                3 => row[x] -% @as(u8, @intCast((@as(u16, left) + @as(u16, up)) >> 1)),
                4 => row[x] -% paeth(left, up, up_left),
                else => unreachable,
            };
        }
    }
    return out;
}

pub fn filterRows(allocator: Allocator, pixels: []const u8, width: usize, height: usize, bpp: usize, filter_type: u8) ![]u8 {
    return filterPacked(allocator, pixels, width * bpp, height, bpp, &.{filter_type});
}

/// Rewrites the checksum of every chunk that still lies inside `file`, so that
/// damaged bytes reach the code behind the checksum test.
pub fn repairCrcs(file: []u8) void {
    var pos: usize = png.png_signature.len;
    while (pos < file.len and file.len - pos >= 12) {
        const len: usize = std.mem.readInt(u32, file[pos..][0..4], .big);
        if (len > file.len - pos - 12) return;
        const crc = std.hash.Crc32.hash(file[pos + 4 .. pos + 8 + len]);
        std.mem.writeInt(u32, file[pos + 8 + len ..][0..4], crc, .big);
        pos += 12 + len;
    }
}

pub fn expectPixelHash(pixels: []const u8, expected_hex: *const [64]u8) !void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(pixels, &digest, .{});
    try testing.expectEqualStrings(expected_hex, &std.fmt.bytesToHex(digest, .lower));
}

/// 8x8 RGBA checkerboard, compressed by zlib with Huffman codes and matches.
pub const checker_png = [_]u8{
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x08, 0x08, 0x06, 0x00, 0x00, 0x00, 0xc4, 0x0f, 0xbe,
    0x8b, 0x00, 0x00, 0x00, 0x1c, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0xb8, 0xb7, 0x76, 0xdf,
    0x7f, 0x01, 0x05, 0x83, 0x06, 0x5c, 0x34, 0x03, 0x3e, 0x49, 0x10, 0xcd, 0x30, 0x2c, 0x4c, 0x00,
    0x00, 0x7b, 0xc4, 0x85, 0x01, 0x2d, 0x39, 0x7b, 0x9b, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e,
    0x44, 0xae, 0x42, 0x60, 0x82,
};

pub const checker_hash = "16cb2688343970f7f402c18530515f6b36b77631171e3b24c8850a65dde1622c";

/// A 1x1 image whose zlib stream inflates to far more than one pixel.
pub const deflate_bomb = [_]u8{
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4,
    0x89, 0x00, 0x00, 0x00, 0x54, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0xed, 0xc1, 0x01, 0x01, 0x00,
    0x00, 0x00, 0x80, 0x90, 0xfe, 0xaf, 0xee, 0x08, 0x0a, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x6a, 0x00, 0x0f, 0x00, 0x01, 0x27, 0xdc, 0xdd,
    0x09, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
};
