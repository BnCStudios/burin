const std = @import("std");
const t = std.testing;
const png = @import("image_codec/png.zig");
const png_encode = @import("image_codec/png_encode.zig");
const ops = @import("img_ops.zig");
const Dir = std.Io.Dir;
const Surface = png.RgbaSurface;
const black = [4]u8{ 0, 0, 0, 255 };
const white = [4]u8{ 255, 255, 255, 255 };
const red = [4]u8{ 255, 0, 0, 255 };
const clear = [4]u8{ 0, 0, 0, 0 };
const single = ops.Size{ .w = 1, .h = 1 };

fn solid(color: [4]u8, comptime count: usize) [count * 4]u8 {
    const pixels: [count][4]u8 = @splat(color);
    return @bitCast(pixels);
}

fn image(width: u32, pixels: []u8) Surface {
    const height = @divExact(pixels.len, 4 * width);
    return .{ .width = width, .height = @intCast(height), .pixels = pixels, .alpha_mode = .straight };
}

test "crop centers horizontally and rejects unrepresentable rectangles" {
    var pixels = solid(black, 21 * 9);
    const src = image(21, &pixels);
    try t.expectEqual(ops.Rect{ .x = 2, .y = 0, .w = 16, .h = 9 }, try ops.centered(src, .{ .w = 16, .h = 9 }));
    try t.expectError(error.InvalidAspect, ops.centered(src, .{ .w = 1, .h = 0 }));
    try t.expectError(error.RectOutOfBounds, ops.crop(t.allocator, src, .{ .x = 0xffffffff, .y = 0, .w = 1, .h = 1 }));
    try t.expectError(error.RectOutOfBounds, ops.crop(t.allocator, src, .{ .x = 1, .y = 1, .w = 21, .h = 9 }));
    try t.expectError(error.InvalidDimensions, ops.crop(t.allocator, src, .{ .x = 0, .y = 0, .w = 0, .h = 1 }));
}

test "bilinear resizing mixes linear light and clamps edges" {
    var pixels = black ++ white;
    var dst = try ops.resize(t.allocator, image(2, &pixels), .{ .w = 3, .h = 2 });
    defer dst.deinit(t.allocator);
    const row = black ++ [4]u8{ 188, 188, 188, 255 } ++ white;
    try t.expectEqualSlices(u8, &(row ++ row), dst.pixels);
    try t.expectError(error.DimensionsExceedLimit, ops.resize(t.allocator, image(2, &pixels), .{ .w = 0xffffffff, .h = 1 }));
    try t.expectError(error.PixelBudgetExceeded, ops.allocate(t.allocator, 16384, 16384));
}

test "resizing ignores color hidden in transparent pixels" {
    var pixels = red ++ [4]u8{ 0, 255, 0, 0 };
    var dst = try ops.resize(t.allocator, image(1, &pixels), single);
    defer dst.deinit(t.allocator);
    try t.expectEqual([4]u8{ 255, 0, 0, 128 }, dst.pixelAt(0, 0));
}

test "diff measures signed linear luminance in both directions" {
    var dark = solid(black, 4);
    var light = black ++ white ++ black ++ black;
    const a = image(2, &dark);
    const b = image(2, &light);
    const same = try ops.diff(t.allocator, a, a, single, 0, null);
    defer t.allocator.free(same.cells);
    try t.expectEqual(0, same.mean_delta_pct);
    try t.expectEqual(0, same.max_channel_diff);
    try t.expectEqual(100, same.opaque_overlap_pct);
    try t.expectEqual(0, same.cells.len);
    const plus = try ops.diff(t.allocator, a, b, single, 25, null);
    defer t.allocator.free(plus.cells);
    try t.expectEqual(25, plus.mean_delta_pct);
    try t.expectEqual(0, plus.cells.len);
    const minus = try ops.diff(t.allocator, b, a, single, 3, null);
    defer t.allocator.free(minus.cells);
    try t.expectEqual(-25, minus.mean_delta_pct);
    try t.expectEqual(-25, minus.cells[0].mean_delta_pct);
    try t.expectEqual(255, minus.max_channel_diff);
}

test "diff uses sRGB transfer and luminance coefficients on uneven grid cells" {
    var dark = solid(black, 3);
    var bright = [4]u8{ 128, 128, 128, 255 } ++ red ++ black;
    const result = try ops.diff(t.allocator, image(3, &dark), image(3, &bright), .{ .w = 2, .h = 1 }, 3, null);
    defer t.allocator.free(result.cells);
    try t.expectEqual(2, result.cells.len);
    try t.expectApproxEqAbs(21.58605001139, result.cells[0].mean_delta_pct, 1e-9);
    try t.expectApproxEqAbs(10.63, result.cells[1].mean_delta_pct, 1e-9);
    try t.expectApproxEqAbs((21.58605001139 + 21.26) / 3.0, result.mean_delta_pct, 1e-9);
}

test "opaque overlap uses intersection over union and ignores hidden RGB in luminance" {
    var left = white ++ black ++ clear;
    var right = white ++ [4]u8{ 255, 255, 255, 0 } ++ black;
    const result = try ops.diff(t.allocator, image(3, &left), image(3, &right), single, 0, null);
    defer t.allocator.free(result.cells);
    try t.expectEqual(0, result.mean_delta_pct);
    try t.expectEqual(100.0 / 3.0, result.opaque_overlap_pct);
    const empty = image(1, left[8..]);
    const same = try ops.diff(t.allocator, empty, empty, single, 0, null);
    defer t.allocator.free(same.cells);
    try t.expectEqual(100, same.opaque_overlap_pct);
}

test "diff and sheet validate geometry and thresholds before allocation" {
    var pixels = solid(black, 4);
    const src = image(2, &pixels);
    try t.expectError(error.SizeMismatch, ops.diff(t.allocator, src, image(4, &pixels), single, 0, null));
    try t.expectError(error.InvalidGrid, ops.diff(t.allocator, src, src, .{ .w = 3, .h = 1 }, 0, null));
    try t.expectError(error.InvalidThreshold, ops.diff(t.allocator, src, src, single, std.math.nan(f64), null));
    const sheet: ops.Sheet = .{ .cell = single, .cols = 2, .pad = 0xffffffff };
    try t.expectError(error.DimensionsExceedLimit, sheet.canvas(t.allocator, 2));
}

fn checkDiffAllocations(allocator: std.mem.Allocator) !void {
    var dark = solid(black, 16);
    var light = solid(white, 16);
    const result = try ops.diff(allocator, image(4, &dark), image(4, &light), .{ .w = 4, .h = 4 }, 0, null);
    defer allocator.free(result.cells);
}

test "diff releases partial grid results on allocation failure" {
    try t.checkAllAllocationFailures(t.allocator, checkDiffAllocations, .{});
}

fn writePng(dir: Dir, name: []const u8, w: u32, h: u32, pixels: []const u8) !void {
    const bytes = try png_encode.encodeRgba(t.allocator, w, h, pixels);
    defer t.allocator.free(bytes);
    try dir.writeFile(t.io, .{ .sub_path = name, .data = bytes });
}

fn readPng(dir: Dir, name: []const u8) !Surface {
    const bytes = try dir.readFileAlloc(t.io, name, t.allocator, .limited(65536));
    defer t.allocator.free(bytes);
    return png.decode(t.allocator, bytes, .{}, .straight);
}

fn run(dir: Dir, comptime args: []const []const u8, expected_error: ?[]const u8) ![]u8 {
    const exe = try Dir.cwd().realPathFileAlloc(t.io, @import("cli_paths").exe, t.allocator);
    defer t.allocator.free(exe);
    const result = try std.process.run(t.allocator, t.io, .{
        .argv = &[_][]const u8{ exe, "img" } ++ args,
        .cwd = .{ .dir = dir },
        .stdout_limit = .limited(65536),
        .stderr_limit = .limited(65536),
    });
    defer t.allocator.free(result.stderr);
    errdefer t.allocator.free(result.stdout);
    if (expected_error) |message| {
        try t.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
        try t.expect(std.mem.find(u8, result.stderr, message) != null);
    } else {
        try t.expectEqualStrings("", result.stderr);
        try t.expect(result.term.success());
    }
    return result.stdout;
}

fn silent(dir: Dir, comptime args: []const []const u8, expected_error: ?[]const u8) !void {
    const stdout = try run(dir, args, expected_error);
    defer t.allocator.free(stdout);
    try t.expectEqualStrings("", stdout);
}

test "img info reports PNG file digest, alpha counts and baseline JPEG dimensions" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writePng(tmp.dir, "sample", 3, 1, &(white ++ clear ++ [4]u8{ 42, 42, 42, 128 }));
    const output = try run(tmp.dir, &.{ "info", "sample", "--json" }, null);
    defer t.allocator.free(output);
    const bytes = try tmp.dir.readFileAlloc(t.io, "sample", t.allocator, .limited(1024));
    defer t.allocator.free(bytes);
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    var buf: [256]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buf,
        \\{{"format":"png","width":3,"height":1,"opaque":false,"alpha_zero_pixels":1,"sha256":"{s}"}}
        \\
    , .{std.fmt.bytesToHex(hash, .lower)});
    try t.expectEqualStrings(expected, output);
    const jpeg = @import("image_codec/jpeg_fixtures.zig").jpeg_444_13x9.jpeg;
    try tmp.dir.writeFile(t.io, .{ .sub_path = "photo.png", .data = jpeg });
    const text = try run(tmp.dir, &.{ "info", "photo.png" }, null);
    defer t.allocator.free(text);
    try t.expect(std.mem.startsWith(u8, text, "format: jpeg\nwidth: 13\nheight: 9\nopaque: true\nalpha_zero_pixels: 0\n"));
}

test "img crop centers 16:9 and exact crop selects the requested pixels" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var pixels = solid(black, 16 * 13);
    for (0..16 * 13) |i| pixels[i * 4] = @intCast(i);
    try writePng(tmp.dir, "src", 16, 13, &pixels);
    try silent(tmp.dir, &.{ "crop", "src", "wide", "--aspect", "16:9" }, null);
    var wide = try readPng(tmp.dir, "wide");
    defer wide.deinit(t.allocator);
    try t.expectEqual(16, wide.width);
    try t.expectEqual(9, wide.height);
    try t.expectEqualSlices(u8, pixels[2 * 64 .. 11 * 64], wide.pixels);
    try silent(tmp.dir, &.{ "crop", "wide", "part", "--y", "2", "--w", "1", "--x", "3", "--h", "2" }, null);
    var part = try readPng(tmp.dir, "part");
    defer part.deinit(t.allocator);
    try t.expectEqual(wide.pixelAt(3, 2), part.pixelAt(0, 0));
    try t.expectEqual(wide.pixelAt(3, 3), part.pixelAt(0, 1));
}

test "img resize and sheet center different sizes with transparent gutters and empty slots" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writePng(tmp.dir, "row", 2, 1, &(black ++ white));
    try silent(tmp.dir, &.{ "resize", "row", "tile", "--w", "3", "--h", "3" }, null);
    var tile = try readPng(tmp.dir, "tile");
    defer tile.deinit(t.allocator);
    try t.expectEqual(3, tile.width);
    try t.expectEqual(3, tile.height);
    try t.expectEqual([4]u8{ 188, 188, 188, 255 }, tile.pixelAt(1, 1));
    try silent(tmp.dir, &.{ "sheet", "sheet", "--cols", "2", "--pad", "1", "row", "tile", "tile" }, null);
    var sheet = try readPng(tmp.dir, "sheet");
    defer sheet.deinit(t.allocator);
    try t.expectEqual(7, sheet.width);
    try t.expectEqual(7, sheet.height);
    try t.expectEqual(black, sheet.pixelAt(0, 1));
    try t.expectEqual(white, sheet.pixelAt(1, 1));
    try t.expectEqual(clear, sheet.pixelAt(0, 0));
    try t.expectEqual(clear, sheet.pixelAt(3, 1));
    try t.expectEqual(clear, sheet.pixelAt(4, 3));
    try t.expectEqual(white, sheet.pixelAt(6, 2));
    try t.expectEqual(white, sheet.pixelAt(2, 6));
    try t.expectEqual(clear, sheet.pixelAt(4, 4));
}

test "img diff reports signed cells, writes heatmap and rejects mismatched dimensions" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writePng(tmp.dir, "a", 2, 1, &(white ++ white));
    try writePng(tmp.dir, "b", 2, 1, &(white ++ black));
    const stdout = try run(tmp.dir, &.{ "diff", "a", "b", "--grid", "2x1", "--out", "heat", "--json" }, null);
    defer t.allocator.free(stdout);
    const report = try std.json.parseFromSlice(ops.Diff, t.allocator, stdout, .{});
    defer report.deinit();
    try t.expectEqual(-50, report.value.mean_delta_pct);
    try t.expectEqual(3, report.value.threshold_pct);
    try t.expectEqual(1, report.value.cells.len);
    try t.expectEqual(ops.Cell{ .x = 1, .y = 0, .mean_delta_pct = -100 }, report.value.cells[0]);
    var heat = try readPng(tmp.dir, "heat");
    defer heat.deinit(t.allocator);
    try t.expectEqual(black, heat.pixelAt(0, 0));
    try t.expectEqual([4]u8{ 255, 255, 0, 255 }, heat.pixelAt(1, 0));
    try writePng(tmp.dir, "small", 1, 1, &red);
    try silent(tmp.dir, &.{ "diff", "a", "small", "--out", "a" }, "SizeMismatch");
    var original = try readPng(tmp.dir, "a");
    defer original.deinit(t.allocator);
    try t.expectEqualSlices(u8, &(white ++ white), original.pixels);
}

test "img rejects partial, duplicate, mixed and invalid options" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writePng(tmp.dir, "a", 1, 1, &white);
    try silent(tmp.dir, &.{ "crop", "a", "b", "--aspect", "16:9", "--x", "0" }, "InvalidArguments");
    try silent(tmp.dir, &.{ "crop", "a", "b", "--x", "0", "--w", "1", "--h", "1" }, "InvalidArguments");
    try silent(tmp.dir, &.{ "resize", "a", "b", "--w", "1", "--h", "1", "--h", "2" }, "InvalidArguments");
    try silent(tmp.dir, &.{ "diff", "a", "a", "--threshold", "NaN" }, "InvalidThreshold");
    try silent(tmp.dir, &.{ "sheet", "b", "--cols", "0", "a" }, "InvalidArguments");
    try silent(tmp.dir, &.{ "info", "a", "--unknown" }, "InvalidArguments");
}

test "img diff does not flag a cell whose exact mean equals threshold" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const black_px = [4]u8{ 0, 0, 0, 255 };
    const translucent_white = [4]u8{ 255, 255, 255, 51 };
    var a_pixels: [400]u8 = undefined;
    var b_pixels: [400]u8 = undefined;
    for (0..100) |i| {
        a_pixels[i * 4 ..][0..4].* = black_px;
        b_pixels[i * 4 ..][0..4].* = if (i < 15) translucent_white else black_px;
    }
    try writePng(tmp.dir, "a.png", 10, 10, &a_pixels);
    try writePng(tmp.dir, "b.png", 10, 10, &b_pixels);
    const out = try run(tmp.dir, &.{ "diff", "a.png", "b.png", "--grid", "1x1", "--threshold", "3", "--json" }, null);
    defer t.allocator.free(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, t.allocator, out, .{});
    defer parsed.deinit();
    try t.expectEqual(0, parsed.value.object.get("cells").?.array.items.len);
}
