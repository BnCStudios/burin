//! Operations on straight-alpha RGBA surfaces from the image codec.
const std = @import("std");
const surface = @import("image_codec/surface.zig");
const png_encode = @import("image_codec/png_encode.zig");
const Allocator = std.mem.Allocator;
const Surface = surface.RgbaSurface;

// Accept the encoder's largest stored PNG, including scanline and block overhead.
pub const limits: surface.Limits = .{
    .max_width = png_encode.max_png_dim,
    .max_height = png_encode.max_png_dim,
    .max_pixels = png_encode.max_png_pixels,
    .max_compressed_bytes = 129 * 1024 * 1024,
};

pub const Size = struct { w: u32, h: u32 };
pub const Rect = struct { x: u32, y: u32, w: u32, h: u32 };

pub fn allocate(allocator: Allocator, w: u32, h: u32) !Surface {
    const count = try limits.validateDimensions(w, h);
    return .{
        .width = w,
        .height = h,
        .alpha_mode = .straight,
        .pixels = try allocator.alloc(u8, @intCast(count * 4)),
    };
}

pub fn centered(src: Surface, aspect: Size) !Rect {
    if (aspect.w == 0 or aspect.h == 0) return error.InvalidAspect;
    // Keep the full limiting dimension and round the other to the nearest pixel.
    const wide = @as(u64, src.width) * aspect.h;
    const tall = @as(u64, src.height) * aspect.w;
    var w = src.width;
    var h = src.height;
    if (wide > tall) {
        w = @intCast((tall + aspect.h / 2) / aspect.h);
    } else {
        h = @intCast((wide + aspect.w / 2) / aspect.w);
    }
    if (w == 0 or h == 0) return error.InvalidAspect;
    return .{ .x = (src.width - w) / 2, .y = (src.height - h) / 2, .w = w, .h = h };
}

fn copyRect(dst: Surface, x: u32, y: u32, src: Surface, rect: Rect) !void {
    if (rect.x > src.width or rect.w > src.width - rect.x or
        rect.y > src.height or rect.h > src.height - rect.y or
        x > dst.width or rect.w > dst.width - x or
        y > dst.height or rect.h > dst.height - y) return error.RectOutOfBounds;

    const len = rect.w * 4;
    for (0..rect.h) |row| {
        const from = (row + rect.y) * src.stride() + rect.x * 4;
        const to = (row + y) * dst.stride() + x * 4;
        @memcpy(dst.pixels[to..][0..len], src.pixels[from..][0..len]);
    }
}

pub fn crop(allocator: Allocator, src: Surface, rect: Rect) !Surface {
    var dst = try allocate(allocator, rect.w, rect.h);
    errdefer dst.deinit(allocator);
    try copyRect(dst, 0, 0, src, rect);
    return dst;
}

pub const Sheet = struct {
    cell: Size,
    cols: u32,
    pad: u32,

    pub fn canvas(self: Sheet, allocator: Allocator, count: usize) !Surface {
        if (self.cols == 0 or count == 0) return error.InvalidSheet;
        const rows: u32 = std.math.cast(u32, 1 + (count - 1) / self.cols) orelse return error.InvalidSheet;
        const w = self.cols *| self.cell.w +| (self.cols - 1) *| self.pad;
        const h = rows *| self.cell.h +| (rows - 1) *| self.pad;
        const dst = try allocate(allocator, w, h);
        @memset(dst.pixels, 0);
        return dst;
    }

    pub fn place(self: Sheet, dst: Surface, index: u32, src: Surface) !void {
        if (src.width > self.cell.w or src.height > self.cell.h) return error.TileTooLarge;
        const x = (index % self.cols) *| (self.cell.w +| self.pad) +| (self.cell.w - src.width) / 2;
        const y = (index / self.cols) *| (self.cell.h +| self.pad) +| (self.cell.h - src.height) / 2;
        try copyRect(dst, x, y, src, .{ .x = 0, .y = 0, .w = src.width, .h = src.height });
    }
};

fn float(n: anytype) f64 {
    return @floatFromInt(n);
}

const Linear = [256]f64;

fn linearTable() Linear {
    var table: Linear = undefined;
    for (&table, 0..) |*entry, i| {
        const c = float(i) / 255;
        entry.* = if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4);
    }
    return table;
}

fn srgb(c: f64) u8 {
    const v = if (c <= 0.0031308) 12.92 * c else 1.055 * std.math.pow(f64, c, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(255 * std.math.clamp(v, 0, 1)));
}

const Sample = struct {
    lo: u32,
    hi: u32,
    t: f64,

    fn at(i: usize, input: u32, output: u32) Sample {
        const pos = std.math.clamp((float(i) + 0.5) * float(input) / float(output) - 0.5, 0, float(input - 1));
        const lo: u32 = @intFromFloat(pos);
        return .{ .lo = lo, .hi = @min(lo + 1, input - 1), .t = pos - float(lo) };
    }
};

/// Bilinear interpolation at pixel centers, in premultiplied linear light.
pub fn resize(allocator: Allocator, src: Surface, size: Size) !Surface {
    const dst = try allocate(allocator, size.w, size.h);
    const linear = linearTable();
    for (0..size.h) |row| {
        const y = Sample.at(row, src.height, size.h);
        for (0..size.w) |col| {
            const x = Sample.at(col, src.width, size.w);
            const pixels = [_][4]u8{
                src.pixelAt(x.lo, y.lo), src.pixelAt(x.hi, y.lo),
                src.pixelAt(x.lo, y.hi), src.pixelAt(x.hi, y.hi),
            };
            const weights = [_]f64{
                (1 - x.t) * (1 - y.t), x.t * (1 - y.t),
                (1 - x.t) * y.t,       x.t * y.t,
            };
            var alpha: f64 = 0;
            var rgb: [3]f64 = @splat(0);
            for (pixels, weights) |p, weight| {
                const a = weight * float(p[3]);
                alpha += a;
                for (&rgb, 0..) |*c, k| c.* += a * linear[p[k]];
            }
            const out = dst.pixels[(row * size.w + col) * 4 ..][0..4];
            out[3] = @intFromFloat(@round(alpha));
            for (rgb, 0..) |c, k| out[k] = if (out[3] == 0) 0 else srgb(c / alpha);
        }
    }
    return dst;
}

fn luminance(linear: *const Linear, p: [4]u8) f64 {
    const l = 0.2126 * linear[p[0]] + 0.7152 * linear[p[1]] + 0.0722 * linear[p[2]];
    return l * (float(p[3]) / 255);
}

pub const Cell = struct { x: u32, y: u32, mean_delta_pct: f64 };
pub const Diff = struct {
    mean_delta_pct: f64,
    max_channel_diff: u8,
    opaque_overlap_pct: f64,
    grid: Size,
    threshold_pct: f64,
    cells: []const Cell,
};

/// Cells are row-major. The caller owns the returned cells and any heatmap.
pub fn diff(allocator: Allocator, a: Surface, b: Surface, grid: Size, threshold: f64, heatmap: ?Surface) !Diff {
    if (a.width != b.width or a.height != b.height) return error.SizeMismatch;
    if (grid.w == 0 or grid.h == 0 or grid.w > a.width or grid.h > a.height or
        grid.w * grid.h > 65536) return error.InvalidGrid;
    if (!std.math.isFinite(threshold) or threshold < 0 or threshold > 100) return error.InvalidThreshold;
    if (heatmap) |map| {
        if (map.width != a.width or map.height != a.height) return error.SizeMismatch;
    }
    const linear = linearTable();
    var cells: std.ArrayList(Cell) = .empty;
    defer cells.deinit(allocator);
    var total: f64 = 0;
    var total_comp: f64 = 0;
    var max_diff: u8 = 0;
    var overlap: usize = 0;
    var either: usize = 0;
    for (0..grid.h) |gy| {
        const top = gy * a.height / grid.h;
        const bottom = (gy + 1) * a.height / grid.h;
        for (0..grid.w) |gx| {
            const left = gx * a.width / grid.w;
            const right = (gx + 1) * a.width / grid.w;
            var sum: f64 = 0;
            var sum_comp: f64 = 0;
            for (top..bottom) |y| {
                for (left..right) |x| {
                    const offset = (y * a.width + x) * 4;
                    const pa = a.pixels[offset..][0..4].*;
                    const pb = b.pixels[offset..][0..4].*;
                    const delta = luminance(&linear, pb) - luminance(&linear, pa);
                    const next_sum = sum + delta;
                    sum_comp += if (@abs(sum) >= @abs(delta)) (sum - next_sum) + delta else (delta - next_sum) + sum;
                    sum = next_sum;
                    if (pa[3] == 255 and pb[3] == 255) overlap += 1;
                    if (pa[3] == 255 or pb[3] == 255) either += 1;
                    var peak: u8 = 0;
                    for (pa, pb) |ca, cb| peak = @max(peak, @max(ca, cb) - @min(ca, cb));
                    max_diff = @max(max_diff, peak);
                    if (heatmap) |map| {
                        map.pixels[offset..][0..4].* = .{ peak *| 2, (peak -| 127) *| 2, 0, 255 };
                    }
                }
            }
            const cell_sum = sum + sum_comp;
            const next_total = total + cell_sum;
            total_comp += if (@abs(total) >= @abs(cell_sum)) (total - next_total) + cell_sum else (cell_sum - next_total) + total;
            total = next_total;
            const mean = 100 * cell_sum / float((bottom - top) * (right - left));
            const eps = 1e-12 * @max(1.0, @abs(threshold));
            if (@abs(mean) > threshold + eps) try cells.append(allocator, .{
                .x = @intCast(gx),
                .y = @intCast(gy),
                .mean_delta_pct = mean,
            });
        }
    }
    return .{
        .mean_delta_pct = 100 * (total + total_comp) / float(a.pixelCount()),
        .max_channel_diff = max_diff,
        .opaque_overlap_pct = if (either == 0) 100 else 100 * float(overlap) / float(either),
        .grid = grid,
        .threshold_pct = threshold,
        .cells = try cells.toOwnedSlice(allocator),
    };
}
