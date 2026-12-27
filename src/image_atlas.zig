const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const instance = @import("instance.zig");
const theme = @import("theme.zig");

/// Size of every empty atlas, and of a fixed atlas for its whole life.
/// Read `ImageAtlas.width` and `ImageAtlas.height` for the live size.
pub const IMG_ATLAS_W: u32 = 512;
pub const IMG_ATLAS_H: u32 = 512;
pub const IMAGE_ATLAS_W: u32 = IMG_ATLAS_W;
pub const IMAGE_ATLAS_H: u32 = IMG_ATLAS_H;
/// Largest width or height of a growable atlas, and of one image inside it.
pub const MAX_IMAGE_ATLAS_DIM: u32 = 4096;
pub const MAX_IMAGES: u32 = 128;
pub const IMG_PADDING: u32 = 2;

/// Aspect-ratio fitting mode for `Kind.image` textured quads.
pub const ImageFit = enum(u8) {
    /// Stretches the source image UV box to fill `dst_rect` directly.
    stretch = 0,
    /// Fills `dst_rect` completely while preserving aspect ratio by center-cropping the source UV box.
    cover = 1,
    /// Fits the entire source image inside `dst_rect` while preserving aspect ratio (letterboxed/pillarboxed).
    contain = 2,
};

/// Compositing blend mode for `Kind.image` textured quads.
pub const ImageBlend = enum(u8) {
    normal = 0,
    multiply = 1,
};

pub const FittedImageQuad = struct {
    rect: [4]f32,
    uv: [4]f32,
    /// Quad-space span `t` may sample, as `[lo_x, lo_y, 1 - hi_x, 1 - hi_y]`.
    /// Carried in the image instance's otherwise unused `shadow_rgba` lane,
    /// marked by `FLAG_IMAGE_TAPS`. The zero default leaves `t` unconstrained.
    taps: [4]f32 = @splat(0),

    pub fn toInstance(
        self: FittedImageQuad,
        corner_radius: f32,
        tint: theme.Color,
        border_color: theme.Color,
        border_width: f32,
        clip_rect: ?[4]f32,
        node_id: u32,
        z_order: u32,
    ) instance.Instance {
        return self.toInstanceWithBlend(.normal, corner_radius, tint, border_color, border_width, clip_rect, node_id, z_order);
    }

    pub fn toInstanceWithBlend(
        self: FittedImageQuad,
        blend: ImageBlend,
        corner_radius: f32,
        tint: theme.Color,
        border_color: theme.Color,
        border_width: f32,
        clip_rect: ?[4]f32,
        node_id: u32,
        z_order: u32,
    ) instance.Instance {
        var flags: u32 = 0;
        var clip: [4]f32 = .{ 0, 0, 0, 0 };
        if (clip_rect) |cr| {
            flags |= instance.Instance.FLAG_CLIP_ENABLED;
            clip = cr;
        }
        if (blend == .multiply) {
            flags |= instance.Instance.FLAG_BLEND_MULTIPLY;
        }
        if (!std.mem.allEqual(f32, &self.taps, 0)) flags |= instance.Instance.FLAG_IMAGE_TAPS;
        return .{
            .rect = self.rect,
            .radii = self.uv,
            .fill_rgba = tint,
            .border_rgba = border_color,
            .shadow_rgba = self.taps,
            .border_width = border_width,
            .shadow_offset_x = @max(0.0, corner_radius),
            .clip_rect = clip,
            .kind = @backingInt(instance.Kind.image),
            .flags = flags,
            .node_id = node_id,
            .z_order = z_order,
        };
    }
};

pub const ImageEntry = struct {
    occupied: bool = false,
    content_hash: u64 = 0,
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,
    /// Logical width/height for a sprite viewport. The packed texel
    /// rectangle stays unchanged when the sheet uses a different ratio.
    source_aspect: ?f32 = null,
    /// A cell sliced from a sheet. Its neighbors share an unpadded edge,
    /// so bilinear taps stay on this rectangle's own texel centers.
    sprite: bool = false,

    pub fn aspect(self: ImageEntry) f32 {
        if (self.source_aspect) |ratio| if (std.math.isFinite(ratio) and ratio > 0) return ratio;
        return @as(f32, @floatFromInt(@max(1, self.w))) / @as(f32, @floatFromInt(@max(1, self.h)));
    }
};

/// Computes the destination screen quad `[x, y, w, h]` and atlas UV box `[u_min, v_min, u_max, v_max]`
/// for rendering `entry` inside `dst_rect` using `fit` (`.stretch`, `.cover`, or `.contain`).
/// Sprite cells also carry their texel-center span; the UV box itself is never shrunk.
pub fn computeFittedImageQuad(dst_rect: [4]f32, entry: *const ImageEntry, fit: ImageFit) FittedImageQuad {
    var quad = fitImageQuad(dst_rect, entry, fit);
    if (entry.sprite) quad.taps = spriteTaps(entry, quad.uv);
    return quad;
}

/// Maps the first and last texel centers of `entry` into the quad space of `uv`.
/// Cropped axes whose centers fall outside the box clamp to a no-op 0 or 1,
/// and a one-texel axis collapses onto its single center.
fn spriteTaps(entry: *const ImageEntry, uv: [4]f32) [4]f32 {
    const x0: f32 = @floatFromInt(entry.x);
    const y0: f32 = @floatFromInt(entry.y);
    const sw: f32 = @max(1.0, @as(f32, @floatFromInt(entry.w)));
    const sh: f32 = @max(1.0, @as(f32, @floatFromInt(entry.h)));
    const uw = uv[2] - uv[0];
    const vh = uv[3] - uv[1];
    if (!(uw > 0.0 and vh > 0.0)) return @splat(0);
    return .{
        std.math.clamp((x0 + 0.5 - uv[0]) / uw, 0.0, 1.0),
        std.math.clamp((y0 + 0.5 - uv[1]) / vh, 0.0, 1.0),
        1.0 - std.math.clamp((x0 + sw - 0.5 - uv[0]) / uw, 0.0, 1.0),
        1.0 - std.math.clamp((y0 + sh - 0.5 - uv[1]) / vh, 0.0, 1.0),
    };
}

fn fitImageQuad(dst_rect: [4]f32, entry: *const ImageEntry, fit: ImageFit) FittedImageQuad {
    const dx = dst_rect[0];
    const dy = dst_rect[1];
    const dw = @max(0.0, dst_rect[2]);
    const dh = @max(0.0, dst_rect[3]);

    const u_min: f32 = @floatFromInt(entry.x);
    const v_min: f32 = @floatFromInt(entry.y);
    const sw: f32 = @max(1.0, @as(f32, @floatFromInt(entry.w)));
    const sh: f32 = @max(1.0, @as(f32, @floatFromInt(entry.h)));

    if (dw <= 0.0 or dh <= 0.0 or fit == .stretch) {
        return .{
            .rect = .{ dx, dy, dw, dh },
            .uv = .{ u_min, v_min, u_min + sw, v_min + sh },
        };
    }

    const dst_aspect = dw / dh;
    const src_aspect = entry.aspect();

    switch (fit) {
        .stretch => unreachable,
        .cover => {
            if (dst_aspect > src_aspect) {
                // Destination is wider than source: crop top/bottom of source UV.
                // Keep a representable interval even for extreme sprite ratios.
                const crop_h = @max(sh * (src_aspect / dst_aspect), (v_min + sh) * std.math.floatEps(f32));
                const y_inset = (sh - crop_h) * 0.5;
                return .{
                    .rect = .{ dx, dy, dw, dh },
                    .uv = .{ u_min, v_min + y_inset, u_min + sw, v_min + y_inset + crop_h },
                };
            } else {
                // Destination is taller than source: crop left/right of source UV.
                const crop_w = @max(sw * (dst_aspect / src_aspect), (u_min + sw) * std.math.floatEps(f32));
                const x_inset = (sw - crop_w) * 0.5;
                return .{
                    .rect = .{ dx, dy, dw, dh },
                    .uv = .{ u_min + x_inset, v_min, u_min + x_inset + crop_w, v_min + sh },
                };
            }
        },
        .contain => {
            if (dst_aspect > src_aspect) {
                // Destination is wider than source: pillarbox X.
                const fit_w = dh * src_aspect;
                const x_off = (dw - fit_w) * 0.5;
                return .{
                    .rect = .{ dx + x_off, dy, fit_w, dh },
                    .uv = .{ u_min, v_min, u_min + sw, v_min + sh },
                };
            } else {
                // Destination is taller than source: letterbox Y.
                const fit_h = dw / src_aspect;
                const y_off = (dh - fit_h) * 0.5;
                return .{
                    .rect = .{ dx, dy + y_off, dw, fit_h },
                    .uv = .{ u_min, v_min, u_min + sw, v_min + sh },
                };
            }
        },
    }
}

/// Heap side of a growable atlas, found by the atlas address. `ImageAtlas.reset`
/// also initializes raw storage, so it can never read an owner pointer out of the
/// atlas itself. This registry lets it free grown texels without that read.
const Growth = struct {
    owner: *const ImageAtlas,
    gpa: Allocator,
    pixels: []u8 = &.{},
    next: ?*Growth = null,

    var lock: std.atomic.Mutex = .unlocked;
    var head: ?*Growth = null;

    fn acquire() void {
        while (!lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn find(owner: *const ImageAtlas) ?*Growth {
        acquire();
        defer lock.unlock();
        var it = head;
        while (it) |g| : (it = g.next) if (g.owner == owner) return g;
        return null;
    }

    fn link(self: *Growth) void {
        acquire();
        defer lock.unlock();
        self.next = head;
        head = self;
    }

    fn unlink(owner: *const ImageAtlas) ?*Growth {
        acquire();
        defer lock.unlock();
        var slot = &head;
        while (slot.*) |g| : (slot = &g.next) if (g.owner == owner) {
            slot.* = g.next;
            return g;
        };
        return null;
    }

    fn freePixels(self: *Growth) void {
        self.gpa.free(self.pixels);
        self.pixels = &.{};
    }

    fn destroy(self: *Growth) void {
        self.freePixels();
        self.gpa.destroy(self);
    }
};

/// Content-addressed RGBA8 shelf texture atlas.
/// Duplicate image uploads deduplicate by 64-bit FNV-1a content hash.
///
/// An atlas made with `.{}` or `reset` is fixed at 512x512 and never allocates.
/// One made with `initGrowable` starts at the same size and doubles either side, up
/// to `MAX_IMAGE_ATLAS_DIM`, when an upload does not fit. Growth keeps every entry's
/// texel rectangle, so entries and instances built earlier stay valid.
pub const ImageAtlas = struct {
    /// Texels while the atlas is 512x512. Use `texels` to read an atlas that may have grown.
    pixels: [IMG_ATLAS_W * IMG_ATLAS_H * 4]u8 = @splat(0),
    /// Replaces `pixels` once the atlas has grown.
    grown: ?[]u8 = null,
    /// Live texture size in texels. Always powers of two.
    width: u32 = IMG_ATLAS_W,
    height: u32 = IMG_ATLAS_H,
    entries: [MAX_IMAGES]ImageEntry = @splat(.{}),
    entry_count: u32 = 0,
    shelf_x: u32 = IMG_PADDING,
    shelf_y: u32 = IMG_PADDING,
    shelf_h: u32 = 0,
    /// Finished shelves above the current one. Their free right ends take later images,
    /// which matters most after the atlas widens.
    closed: [MAX_IMAGES]Shelf = @splat(.{}),
    closed_count: u32 = 0,
    generation: u32 = 1,

    const Shelf = struct { x: u32 = 0, y: u32 = 0, h: u32 = 0 };

    /// Where one image goes, and the atlas size that spot needs.
    const Placement = struct {
        x: u32,
        y: u32,
        width: u32,
        height: u32,
        spot: union(enum) { current, new_shelf, closed: u32 },

        /// Prefers less memory, then the spot that keeps the packed area shorter.
        fn betterThan(self: Placement, other: Placement) bool {
            const area = self.width * self.height;
            const other_area = other.width * other.height;
            return area < other_area or (area == other_area and self.y < other.y);
        }
    };

    // Starts past the default field value so a fresh atlas's first mutation is observable.
    var next_img_atlas_gen: std.atomic.Value(u32) = std.atomic.Value(u32).init(2);

    /// Returns a stamp that is nonzero and differs from `current`, including across wrap.
    fn advanceGeneration(counter: *std.atomic.Value(u32), current: u32) u32 {
        while (true) {
            const g = counter.fetchAdd(1, .monotonic);
            if (g != 0 and g != current) return g;
        }
    }

    fn nextGeneration(self: *const ImageAtlas) u32 {
        return advanceGeneration(&next_img_atlas_gen, self.generation);
    }

    /// Initializes raw storage as an empty 512x512 atlas that grows with `gpa`.
    /// Keep the atlas at one address, and call `deinit` before freeing it.
    /// On failure the storage is untouched.
    pub fn initGrowable(self: *ImageAtlas, gpa: Allocator) Allocator.Error!void {
        const growth = try gpa.create(Growth);
        growth.* = .{ .owner = self, .gpa = gpa };
        if (Growth.unlink(self)) |old| old.destroy();
        growth.link();
        self.reset();
    }

    /// Frees everything a growable atlas allocated. A fixed atlas owns nothing, so there it is optional.
    pub fn deinit(self: *ImageAtlas) void {
        if (Growth.unlink(self)) |growth| growth.destroy();
        self.* = undefined;
    }

    /// Live straight RGBA8 texels, `width * height * 4` bytes in rows of `width * 4`.
    /// Valid until the next upload, `reset` or `deinit`.
    pub fn texels(self: *const ImageAtlas) []const u8 {
        return self.grown orelse &self.pixels;
    }

    fn texelsMut(self: *ImageAtlas) []u8 {
        return self.grown orelse &self.pixels;
    }

    /// Empties the atlas. A grown atlas frees its texels, returns to 512x512 and can grow again.
    pub fn reset(self: *ImageAtlas) void {
        if (Growth.find(self)) |growth| growth.freePixels();
        self.grown = null;
        self.width = IMG_ATLAS_W;
        self.height = IMG_ATLAS_H;
        self.closed_count = 0;
        @memset(&self.pixels, 0);
        for (&self.entries) |*e| e.occupied = false;
        self.entry_count = 0;
        self.shelf_x = IMG_PADDING;
        self.shelf_y = IMG_PADDING;
        self.shelf_h = 0;
        // reset also initializes raw allocator storage. Never read the previous generation here.
        self.generation = advanceGeneration(&next_img_atlas_gen, 1);
    }

    const LinearAxis = struct {
        lo: usize,
        hi: usize,
        weight: f32,

        fn init(coord: f32, size: usize) LinearAxis {
            // Atlas UVs measure from texel edges. Clamp the footprint at the outermost centers.
            const p = @min(@max(coord - 0.5, 0.0), @as(f32, @floatFromInt(size - 1)));
            const lo: usize = @intFromFloat(p);
            return .{ .lo = lo, .hi = @min(lo + 1, size - 1), .weight = p - @as(f32, @floatFromInt(lo)) };
        }
    };

    /// Borrows two rows of ImageAtlas.texels without copying them. Keep
    /// the atlas alive at the same address and its pixels unchanged until
    /// the last sample. Reacquire the row after a reset or upload.
    pub const LinearRow = struct {
        const Rgba = @Vector(4, f32);

        top: []const u8,
        bottom: []const u8,
        weight: f32,

        fn horizontal(row: []const u8, x: LinearAxis) Rgba {
            const a: Rgba = @floatFromInt(@as(@Vector(4, u8), row[x.lo * 4 ..][0..4].*));
            const b: Rgba = @floatFromInt(@as(@Vector(4, u8), row[x.hi * 4 ..][0..4].*));
            return a + (b - a) * @as(Rgba, @splat(x.weight));
        }

        pub fn sample(self: LinearRow, u: f32) theme.Color {
            const x = LinearAxis.init(u, self.top.len / 4);
            const a = horizontal(self.top, x);
            const b = horizontal(self.bottom, x);
            const rgba = a + (b - a) * @as(Rgba, @splat(self.weight));
            return rgba * @as(Rgba, @splat(1.0 / 255.0));
        }
    };

    /// Prepare the vertical taps once per scanline. Both coordinates are in atlas texels.
    /// The returned LinearRow borrows this atlas for the duration of sampling.
    pub fn linearRow(self: *const ImageAtlas, v: f32) LinearRow {
        const y = LinearAxis.init(v, self.height);
        const stride = @as(usize, self.width) * 4;
        const px = self.texels();
        return .{
            .top = px[y.lo * stride ..][0..stride],
            .bottom = px[y.hi * stride ..][0..stride],
            .weight = y.weight,
        };
    }

    pub fn lookupByHash(self: *const ImageAtlas, hash: u64) ?*const ImageEntry {
        var i: u32 = 0;
        while (i < self.entry_count) : (i += 1) {
            if (self.entries[i].occupied and self.entries[i].content_hash == hash) {
                return &self.entries[i];
            }
        }
        return null;
    }

    pub fn lookupByHashAndSize(self: *const ImageAtlas, hash: u64, width: u16, height: u16) ?*const ImageEntry {
        var i: u32 = 0;
        while (i < self.entry_count) : (i += 1) {
            const e = &self.entries[i];
            if (e.occupied and e.content_hash == hash and e.w == width and e.h == height) {
                return e;
            }
        }
        return null;
    }

    /// Texels kept free on each outer side of an image. An image too large to leave
    /// that margin runs edge to edge, where samplers clamp anyway.
    fn margin(size: u32) u32 {
        return if (size + IMG_PADDING * 2 > MAX_IMAGE_ATLAS_DIM) 0 else IMG_PADDING;
    }

    /// Finds a spot for a `w`x`h` image if the atlas were `width`x`height`.
    fn placeIn(self: *const ImageAtlas, width: u32, height: u32, w: u32, h: u32) ?Placement {
        const mx = margin(w);
        const my = margin(h);
        var p: Placement = .{ .x = mx, .y = my, .width = width, .height = height, .spot = .current };
        if (self.entry_count > 0) {
            if (self.shelf_x + w + mx <= width) {
                p.x = self.shelf_x;
                p.y = self.shelf_y;
            } else {
                p.y = self.shelf_y + self.shelf_h + IMG_PADDING;
                p.spot = .new_shelf;
            }
        }
        if (p.x + w + mx <= width and p.y + h + my <= height) return p;
        for (self.closed[0..self.closed_count], 0..) |shelf, i| {
            if (h > shelf.h or shelf.x + w + mx > width) continue;
            return .{ .x = shelf.x, .y = shelf.y, .width = width, .height = height, .spot = .{ .closed = @intCast(i) } };
        }
        return null;
    }

    /// Finds the smallest power-of-two size, from the current one up, that takes the image.
    fn placeGrowing(self: *const ImageAtlas, w: u32, h: u32) ?Placement {
        var best: ?Placement = null;
        var height = self.height;
        while (height <= MAX_IMAGE_ATLAS_DIM) : (height *= 2) {
            var width = self.width;
            while (width <= MAX_IMAGE_ATLAS_DIM) : (width *= 2) {
                const p = self.placeIn(width, height, w, h) orelse continue;
                if (best == null or p.betterThan(best.?)) best = p;
            }
        }
        return best;
    }

    /// Moves the texels into a larger zeroed buffer at unchanged coordinates.
    fn growTo(self: *ImageAtlas, growth: *Growth, width: u32, height: u32) Allocator.Error!void {
        assert(width >= self.width and height >= self.height);
        const stride = @as(usize, width) * 4;
        const old_stride = @as(usize, self.width) * 4;
        const next = try growth.gpa.alloc(u8, stride * height);
        @memset(next, 0);
        const old = self.texels();
        for (0..self.height) |row| @memcpy(next[row * stride ..][0..old_stride], old[row * old_stride ..][0..old_stride]);
        growth.freePixels();
        growth.pixels = next;
        self.grown = next;
        self.width = width;
        self.height = height;
    }

    pub const UploadError = error{
        InvalidImageDimensions,
        InvalidImageStride,
        InvalidImageBuffer,
        ImageTooLarge,
        ImageAtlasEntriesFull,
        ImageAtlasPixelsFull,
        OutOfMemory,
    };

    /// Copies one image into the atlas, growing a growable atlas if needed. The returned entry
    /// stays valid until `reset`. Any error leaves the atlas unchanged. `ImageTooLarge` means the
    /// image can never fit, and only a growable atlas can return `OutOfMemory`.
    pub fn uploadRgba(self: *ImageAtlas, width: u16, height: u16, rgba: []const u8) UploadError!*const ImageEntry {
        const row_bytes = std.math.mul(usize, @as(usize, width), 4) catch return error.InvalidImageDimensions;
        return self.uploadRgbaStrided(width, height, rgba, row_bytes);
    }

    pub fn uploadRgbaStrided(
        self: *ImageAtlas,
        width: u16,
        height: u16,
        rgba: []const u8,
        src_stride_bytes: usize,
    ) UploadError!*const ImageEntry {
        if (width == 0 or height == 0) return error.InvalidImageDimensions;
        const w_u32: u32 = width;
        const h_u32: u32 = height;
        if (w_u32 > MAX_IMAGE_ATLAS_DIM or h_u32 > MAX_IMAGE_ATLAS_DIM) return error.ImageTooLarge;
        if ((w_u32 + IMG_PADDING * 2 > self.width or h_u32 + IMG_PADDING * 2 > self.height) and Growth.find(self) == null) {
            return error.ImageTooLarge;
        }
        const row_bytes = std.math.mul(usize, @as(usize, width), 4) catch return error.InvalidImageDimensions;
        if (src_stride_bytes < row_bytes) return error.InvalidImageStride;
        const last_row_off = std.math.mul(usize, @as(usize, height - 1), src_stride_bytes) catch return error.InvalidImageBuffer;
        const min_src_len = std.math.add(usize, last_row_off, row_bytes) catch return error.InvalidImageBuffer;
        if (rgba.len < min_src_len) return error.InvalidImageBuffer;

        const hash = hashImageStrided(width, height, rgba, src_stride_bytes);
        if (self.lookupByHashAndSize(hash, width, height)) |existing| return existing;
        if (self.entry_count >= MAX_IMAGES) return error.ImageAtlasEntriesFull;

        const place = self.placeIn(self.width, self.height, w_u32, h_u32) orelse grow: {
            const growth = Growth.find(self) orelse return error.ImageAtlasPixelsFull;
            const p = self.placeGrowing(w_u32, h_u32) orelse return error.ImageAtlasPixelsFull;
            try self.growTo(growth, p.width, p.height);
            break :grow p;
        };
        const ax = place.x;
        const ay = place.y;
        const next_x = ax + w_u32 + IMG_PADDING;
        switch (place.spot) {
            .closed => |i| self.closed[i].x = next_x,
            .current, .new_shelf => {
                if (place.spot == .new_shelf) {
                    self.closed[self.closed_count] = .{ .x = self.shelf_x, .y = self.shelf_y, .h = self.shelf_h };
                    self.closed_count += 1;
                    self.shelf_h = 0;
                }
                self.shelf_x = next_x;
                self.shelf_y = ay;
                self.shelf_h = @max(self.shelf_h, h_u32);
            },
        }

        const px = self.texelsMut();
        const atlas_w: usize = self.width;
        var row: u32 = 0;
        while (row < height) : (row += 1) {
            const dst_off: usize = (@as(usize, ay + row) * atlas_w + @as(usize, ax)) * 4;
            const src_off: usize = @as(usize, row) * src_stride_bytes;
            @memcpy(px[dst_off..][0..row_bytes], rgba[src_off..][0..row_bytes]);
        }

        // Extrude 1px border texels into the padding gutter to prevent bilinear edge bleed.
        if (ay > 0) {
            const top_src: usize = (@as(usize, ay) * atlas_w + @as(usize, ax)) * 4;
            const top_dst: usize = (@as(usize, ay - 1) * atlas_w + @as(usize, ax)) * 4;
            @memcpy(px[top_dst..][0..row_bytes], px[top_src..][0..row_bytes]);
        }
        if (ay + height < self.height) {
            const bot_src: usize = (@as(usize, ay + height - 1) * atlas_w + @as(usize, ax)) * 4;
            const bot_dst: usize = (@as(usize, ay + height) * atlas_w + @as(usize, ax)) * 4;
            @memcpy(px[bot_dst..][0..row_bytes], px[bot_src..][0..row_bytes]);
        }
        const y_start: u32 = if (ay > 0) ay - 1 else ay;
        const y_end: u32 = if (ay + height < self.height) ay + height + 1 else ay + height;
        var gy: u32 = y_start;
        while (gy < y_end) : (gy += 1) {
            const row_base: usize = @as(usize, gy) * atlas_w;
            if (ax > 0) {
                const l_src = (row_base + @as(usize, ax)) * 4;
                const l_dst = (row_base + @as(usize, ax - 1)) * 4;
                @memcpy(px[l_dst..][0..4], px[l_src..][0..4]);
            }
            if (ax + width < self.width) {
                const r_src = (row_base + @as(usize, ax + width - 1)) * 4;
                const r_dst = (row_base + @as(usize, ax + width)) * 4;
                @memcpy(px[r_dst..][0..4], px[r_src..][0..4]);
            }
        }

        const idx = self.entry_count;
        self.entries[idx] = .{
            .occupied = true,
            .content_hash = hash,
            .x = @intCast(ax),
            .y = @intCast(ay),
            .w = width,
            .h = height,
        };
        self.entry_count += 1;
        self.generation = self.nextGeneration();
        return &self.entries[idx];
    }
};

fn hashImageStrided(width: u16, height: u16, bytes: []const u8, stride_bytes: usize) u64 {
    if (width == 0 or height == 0) return 0;
    const row_bytes: usize = @as(usize, width) * 4;
    if (stride_bytes < row_bytes) return 0;
    const last_off = std.math.mul(usize, @as(usize, height - 1), stride_bytes) catch return 0;
    const needed = std.math.add(usize, last_off, row_bytes) catch return 0;
    if (needed > bytes.len) return 0;

    var h: u64 = 0xcbf29ce484222325;
    const hdr = [_]u8{
        @truncate(width),
        @truncate(width >> 8),
        @truncate(height),
        @truncate(height >> 8),
    };
    for (hdr) |b| {
        h ^= b;
        h *%= 0x100000001b3;
    }
    var row: usize = 0;
    while (row < height) : (row += 1) {
        const off = row * stride_bytes;
        for (bytes[off .. off + row_bytes]) |b| {
            h ^= b;
            h *%= 0x100000001b3;
        }
    }
    return h;
}

pub fn hashImage(width: u16, height: u16, bytes: []const u8) u64 {
    var h: u64 = 14695981039346656037;
    const dims = [4]u8{
        @truncate(width),
        @truncate(width >> 8),
        @truncate(height),
        @truncate(height >> 8),
    };
    for (dims) |b| {
        h ^= b;
        h *%= 1099511628211;
    }
    for (bytes) |b| {
        h ^= b;
        h *%= 1099511628211;
    }
    return h;
}

test "image atlas deduplicates identical RGBA uploads and computes cover/contain aspect-ratio fits" {
    const gpa = std.testing.allocator;
    const ia = try gpa.create(ImageAtlas);
    defer gpa.destroy(ia);
    ia.* = .{};
    ia.reset();

    var img_a: [16 * 8 * 4]u8 = @splat(0xAA); // 2:1 aspect ratio
    var img_b: [16 * 16 * 4]u8 = @splat(0x55);

    const e1 = try ia.uploadRgba(16, 8, &img_a);
    const e2 = try ia.uploadRgba(16, 8, &img_a);
    const e3 = try ia.uploadRgba(16, 16, &img_b);

    try std.testing.expectEqual(e1.x, e2.x);
    try std.testing.expectEqual(@as(u32, 2), ia.entry_count);
    try std.testing.expect(e3.x > e1.x);

    // Fitting a 2:1 image (16x8) into a 1:1 square destination (100x100):
    // - contain: letterboxes Y to (0, 25, 100, 50)
    const contained = computeFittedImageQuad(.{ 0, 0, 100, 100 }, e1, .contain);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), contained.rect[2], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), contained.rect[3], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), contained.rect[1], 0.01);

    // - cover: fills (0, 0, 100, 100) and crops UV width from 16 down to 8 (centered at +4..+12)
    const covered = computeFittedImageQuad(.{ 0, 0, 100, 100 }, e1, .cover);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), covered.rect[2], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), covered.rect[3], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 8.0), covered.uv[2] - covered.uv[0], 0.01);

    // Same raw byte slice uploaded with different dimensions (2x3 vs 3x2) produces distinct content hashes.
    var raw24: [24]u8 = @splat(0x7F);
    const e_2x3 = try ia.uploadRgba(2, 3, &raw24);
    const e_3x2 = try ia.uploadRgba(3, 2, &raw24);
    try std.testing.expect(e_2x3.content_hash != e_3x2.content_hash);
    const found_3x2 = ia.lookupByHash(e_3x2.content_hash) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 3), found_3x2.w);
    try std.testing.expectEqual(@as(u16, 2), found_3x2.h);

    // Verify 1px border gutter extrusion (top, bottom, left, right, and corners) for e1 (0xAA).
    const top_corner = (@as(usize, e1.y - 1) * @as(usize, IMG_ATLAS_W) + @as(usize, e1.x - 1)) * 4;
    const bot_corner = (@as(usize, e1.y + e1.h) * @as(usize, IMG_ATLAS_W) + @as(usize, e1.x + e1.w)) * 4;
    try std.testing.expectEqual(@as(u8, 0xAA), ia.pixels[top_corner]);
    try std.testing.expectEqual(@as(u8, 0xAA), ia.pixels[bot_corner]);
}

test "ImageAtlas rejects invalid dimensions, stride, and truncated buffers without mutating state" {
    const gpa = std.testing.allocator;
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    atlas.reset();

    const before_gen = atlas.generation;
    const before_entries = atlas.entry_count;
    const before_x = atlas.shelf_x;
    const before_y = atlas.shelf_y;

    var small_buf: [12]u8 = @splat(0xFF);
    try std.testing.expectError(error.InvalidImageDimensions, atlas.uploadRgba(0, 4, &small_buf));
    try std.testing.expectError(error.InvalidImageDimensions, atlas.uploadRgba(4, 0, &small_buf));
    try std.testing.expectError(error.ImageTooLarge, atlas.uploadRgba(IMG_ATLAS_W, 2, &small_buf));
    try std.testing.expectError(error.InvalidImageBuffer, atlas.uploadRgba(2, 2, &small_buf));
    try std.testing.expectError(error.InvalidImageStride, atlas.uploadRgbaStrided(2, 2, &small_buf, 4));
    try std.testing.expectError(error.InvalidImageBuffer, atlas.uploadRgbaStrided(2, 2, &small_buf, 16));

    // Atlas state must remain unchanged after all rejected uploads.
    try std.testing.expectEqual(before_gen, atlas.generation);
    try std.testing.expectEqual(before_entries, atlas.entry_count);
    try std.testing.expectEqual(before_x, atlas.shelf_x);
    try std.testing.expectEqual(before_y, atlas.shelf_y);

    // Valid strided upload succeeds.
    var strided_buf: [24]u8 = @splat(0x7F);
    const entry = try atlas.uploadRgbaStrided(2, 2, &strided_buf, 12);
    try std.testing.expectEqual(@as(u16, 2), entry.w);
    try std.testing.expectEqual(@as(u16, 2), entry.h);
    try std.testing.expectEqual(@as(u32, 1), atlas.entry_count);
}

test "ImageAtlas first upload into a default atlas changes generation and pixels" {
    const gpa = std.testing.allocator;
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    atlas.* = .{};

    const before_gen = atlas.generation;
    try std.testing.expect(before_gen != 0);
    var px: [2 * 2 * 4]u8 = @splat(0xC3);
    const entry = try atlas.uploadRgba(2, 2, &px);
    try std.testing.expect(atlas.generation != 0);
    try std.testing.expect(atlas.generation != before_gen);
    const off = (@as(usize, entry.y) * @as(usize, IMG_ATLAS_W) + @as(usize, entry.x)) * 4;
    try std.testing.expectEqual(@as(u8, 0xC3), atlas.pixels[off]);

    // Duplicate uploads and rejections are no-ops for the generation.
    const uploaded_gen = atlas.generation;
    _ = try atlas.uploadRgba(2, 2, &px);
    try std.testing.expectError(error.InvalidImageDimensions, atlas.uploadRgba(0, 2, &px));
    try std.testing.expectEqual(uploaded_gen, atlas.generation);

    // Reset clears pixels and still advances.
    atlas.reset();
    try std.testing.expect(atlas.generation != 0);
    try std.testing.expect(atlas.generation != uploaded_gen);
    try std.testing.expectEqual(@as(u8, 0), atlas.pixels[off]);
    try std.testing.expectEqual(@as(u32, 0), atlas.entry_count);
}

test "ImageAtlas generation stamps skip zero and the current value across wrap" {
    const default_gen = (ImageAtlas{}).generation;
    // A counter in its initial state never hands out the default stamp first.
    var fresh = std.atomic.Value(u32).init(2);
    try std.testing.expectEqual(@as(u32, 3), ImageAtlas.advanceGeneration(&fresh, 2));
    fresh.raw = 2;
    const first = ImageAtlas.advanceGeneration(&fresh, default_gen);
    try std.testing.expect(first != 0 and first != default_gen);
    // Distinct atlases draw distinct stamps from one counter.
    try std.testing.expect(ImageAtlas.advanceGeneration(&fresh, default_gen) != first);

    // Wrap skips zero, and skips a stamp equal to the current one.
    var wrap = std.atomic.Value(u32).init(std.math.maxInt(u32));
    try std.testing.expectEqual(@as(u32, 1), ImageAtlas.advanceGeneration(&wrap, std.math.maxInt(u32)));
    wrap.raw = 0;
    try std.testing.expectEqual(@as(u32, 2), ImageAtlas.advanceGeneration(&wrap, 1));
}

test "computeFittedImageQuad honors source_aspect override with proportional UV cropping" {
    const base: ImageEntry = .{ .occupied = true, .x = 22, .y = 4, .w = 20, .h = 10 };

    // Default (null) uses pixel aspect 2:1.
    const plain_contain = computeFittedImageQuad(.{ 0, 0, 32, 32 }, &base, .contain);
    try std.testing.expectEqual([4]f32{ 0, 8, 32, 16 }, plain_contain.rect);
    try std.testing.expectEqual([4]f32{ 22, 4, 42, 14 }, plain_contain.uv);
    const plain_cover = computeFittedImageQuad(.{ 0, 0, 32, 32 }, &base, .cover);
    try std.testing.expectEqual([4]f32{ 0, 0, 32, 32 }, plain_cover.rect);
    try std.testing.expectEqual([4]f32{ 27, 4, 37, 14 }, plain_cover.uv);

    // Square override (1:1) on 20x10 texels fills 32x32 contain and crops proportionally for cover.
    var square = base;
    square.source_aspect = 1.0;
    const sq_contain = computeFittedImageQuad(.{ 0, 0, 32, 32 }, &square, .contain);
    try std.testing.expectEqual([4]f32{ 0, 0, 32, 32 }, sq_contain.rect);
    try std.testing.expectEqual([4]f32{ 22, 4, 42, 14 }, sq_contain.uv);
    const sq_wide_cover = computeFittedImageQuad(.{ 0, 0, 64, 32 }, &square, .cover);
    try std.testing.expectEqual([4]f32{ 0, 0, 64, 32 }, sq_wide_cover.rect);
    try std.testing.expectEqual([4]f32{ 22, 6.5, 42, 11.5 }, sq_wide_cover.uv);
    const sq_tall_cover = computeFittedImageQuad(.{ 0, 0, 32, 64 }, &square, .cover);
    try std.testing.expectEqual([4]f32{ 0, 0, 32, 64 }, sq_tall_cover.rect);
    try std.testing.expectEqual([4]f32{ 27, 4, 37, 14 }, sq_tall_cover.uv);

    // Invalid overrides fall back to pixel aspect safely.
    for ([_]f32{ 0.0, -1.0, std.math.nan(f32), std.math.inf(f32) }) |bad| {
        var entry = base;
        entry.source_aspect = bad;
        const q = computeFittedImageQuad(.{ 0, 0, 32, 32 }, &entry, .contain);
        try std.testing.expectEqual([4]f32{ 0, 8, 32, 16 }, q.rect);
        try std.testing.expectEqual([4]f32{ 22, 4, 42, 14 }, q.uv);
    }
}

test "sprite cells carry texel-center taps without squeezing fitted UVs" {
    // Plain images keep unconstrained taps and their normal gutter filtering.
    const plain: ImageEntry = .{ .occupied = true, .x = 22, .y = 4, .w = 2, .h = 2 };
    const plain_quad = computeFittedImageQuad(.{ 0, 0, 20, 20 }, &plain, .stretch);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, plain_quad.taps);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, plain_quad.toInstance(0, @splat(1), @splat(0), 0, null, 0, 0).shadow_rgba);

    // A 2x2 cell keeps its full UV box; only taps stop at the outer centers.
    var cell = plain;
    cell.sprite = true;
    for ([_]ImageFit{ .stretch, .contain }) |fit| {
        const q = computeFittedImageQuad(.{ 0, 0, 20, 20 }, &cell, fit);
        try std.testing.expectEqual([4]f32{ 22, 4, 24, 6 }, q.uv);
        try std.testing.expectEqual([4]f32{ 0.25, 0.25, 0.25, 0.25 }, q.taps);
        try std.testing.expectEqual(q.taps, q.toInstance(0, @splat(1), @splat(0), 0, null, 0, 0).shadow_rgba);
    }
    // Cover crops Y to [4.5, 5.5]; both centers lie on its edges, X keeps its inset.
    const covered = computeFittedImageQuad(.{ 0, 0, 40, 20 }, &cell, .cover);
    try std.testing.expectEqual([4]f32{ 22, 4.5, 24, 5.5 }, covered.uv);
    try std.testing.expectEqual([4]f32{ 0.25, 0, 0.25, 0 }, covered.taps);

    // A one-texel cell collapses onto its single center.
    const one: ImageEntry = .{ .occupied = true, .x = 9, .y = 3, .w = 1, .h = 1, .sprite = true };
    const q = computeFittedImageQuad(.{ 0, 0, 20, 20 }, &one, .stretch);
    try std.testing.expectEqual([4]f32{ 9, 3, 10, 4 }, q.uv);
    try std.testing.expectEqual([4]f32{ 0.5, 0.5, 0.5, 0.5 }, q.taps);
}

test "sprite cover keeps a representable crop for extreme logical aspect ratios" {
    // A 2048:1 cell covering 2x128 needs a 2^-17 crop, below half an ulp at 300.
    const wide: ImageEntry = .{ .occupied = true, .x = 300, .y = 0, .w = 1, .h = 1, .source_aspect = 2048.0, .sprite = true };
    const tall: ImageEntry = .{ .occupied = true, .x = 0, .y = 300, .w = 1, .h = 1, .source_aspect = 1.0 / 2048.0, .sprite = true };
    const cases = [_]struct { entry: ImageEntry, dst: [4]f32, axis: usize }{
        .{ .entry = wide, .dst = .{ 0, 0, 2, 128 }, .axis = 0 },
        .{ .entry = tall, .dst = .{ 0, 0, 128, 2 }, .axis = 1 },
    };
    for (cases) |c| {
        const q = computeFittedImageQuad(c.dst, &c.entry, .cover);
        try std.testing.expectEqual(c.dst, q.rect);
        for (0..2) |axis| {
            const lo = q.uv[axis];
            const span = q.uv[axis + 2] - lo;
            const center: f32 = if (axis == c.axis) 300.5 else 0.5;
            try std.testing.expect(std.math.isFinite(span) and span > 0.0);
            // The crop stays on the texel center, within one span.
            try std.testing.expect(@abs((lo + q.uv[axis + 2]) * 0.5 - center) <= span);
            // Both tap bounds resolve to that single texel center.
            try std.testing.expectEqual(center, lo + q.taps[axis] * span);
            try std.testing.expectEqual(center, lo + (1.0 - q.taps[axis + 2]) * span);
        }
    }
}

test "FittedImageQuad.toInstanceWithBlend encodes multiply flag without altering ABI or normal path" {
    const entry: ImageEntry = .{ .occupied = true, .x = 8, .y = 12, .w = 32, .h = 16 };
    const quad = computeFittedImageQuad(.{ 10, 20, 64, 32 }, &entry, .cover);
    const clip: [4]f32 = .{ 0, 0, 100, 100 };

    const normal = quad.toInstance(6.0, .{ 1, 1, 1, 1 }, .{ 0, 0, 0, 0 }, 0.0, clip, 42, 7);
    const explicit_normal = quad.toInstanceWithBlend(.normal, 6.0, .{ 1, 1, 1, 1 }, .{ 0, 0, 0, 0 }, 0.0, clip, 42, 7);
    const multiplied = quad.toInstanceWithBlend(.multiply, 6.0, .{ 1, 1, 1, 1 }, .{ 0, 0, 0, 0 }, 0.0, clip, 42, 7);

    try std.testing.expectEqual(@as(usize, 128), @sizeOf(instance.Instance));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&normal), std.mem.asBytes(&explicit_normal));
    try std.testing.expect(!normal.multiplyBlendEnabled());
    try std.testing.expect(multiplied.multiplyBlendEnabled());
    try std.testing.expect(multiplied.clipEnabled());
    try std.testing.expectEqual(normal.flags | instance.Instance.FLAG_BLEND_MULTIPLY, multiplied.flags);
    try std.testing.expectEqual(normal.rect, multiplied.rect);
    try std.testing.expectEqual(normal.radii, multiplied.radii);
    try std.testing.expectEqual(normal.clip_rect, multiplied.clip_rect);
    try std.testing.expectEqual(normal.shadow_offset_x, multiplied.shadow_offset_x);
    multiplied.assertValid();
}

/// Shared by the image tests in other files. Empty outside test builds.
pub const test_support = if (@import("builtin").is_test) struct {
    /// Opaque RGBA8 image whose texels name their own coordinates.
    pub fn coordinateImage(gpa: Allocator, width: u32, height: u32) ![]u8 {
        const px = try gpa.alloc(u8, @as(usize, width) * height * 4);
        for (0..height) |y| for (0..width) |x| {
            px[(y * width + x) * 4 ..][0..4].* = .{ @truncate(x), @truncate(y), @truncate((x >> 8) << 4 | (y >> 8)), 255 };
        };
        return px;
    }
} else struct {};
const coordinateImage = test_support.coordinateImage;

/// Checks that `entry` holds exactly `src` and that its outer texels repeat into the gutter.
fn expectResident(atlas: *const ImageAtlas, entry: ImageEntry, src: []const u8) !void {
    const px = atlas.texels();
    const stride = @as(usize, atlas.width) * 4;
    const row_bytes = @as(usize, entry.w) * 4;
    try std.testing.expectEqual(stride * atlas.height, px.len);
    try std.testing.expect(@as(u32, entry.x) + entry.w <= atlas.width and @as(u32, entry.y) + entry.h <= atlas.height);
    for (0..entry.h) |row| {
        const off = (entry.y + row) * stride + @as(usize, entry.x) * 4;
        const want = src[row * row_bytes ..][0..row_bytes];
        try std.testing.expect(std.mem.eql(u8, want, px[off..][0..row_bytes]));
        if (entry.x > 0) try std.testing.expectEqualSlices(u8, want[0..4], px[off - 4 ..][0..4]);
        if (@as(u32, entry.x) + entry.w < atlas.width) try std.testing.expectEqualSlices(u8, want[row_bytes - 4 ..], px[off + row_bytes ..][0..4]);
    }
}

test "growable ImageAtlas keeps small icons at 512x512 without allocating texels" {
    var counted = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const atlas = try std.testing.allocator.create(ImageAtlas);
    defer std.testing.allocator.destroy(atlas);
    try atlas.initGrowable(counted.allocator());
    defer atlas.deinit();
    const idle = counted.allocated_bytes;

    for (0..MAX_IMAGES) |i| {
        const icon: [32 * 32]u32 = @splat(@as(u32, @intCast(i)) | 0xFF000000);
        _ = try atlas.uploadRgba(32, 32, std.mem.sliceAsBytes(&icon));
    }
    try std.testing.expectEqual(MAX_IMAGES, atlas.entry_count);
    try std.testing.expectEqual([2]u32{ 512, 512 }, .{ atlas.width, atlas.height });
    try std.testing.expect(atlas.grown == null);
    try std.testing.expectEqual(idle, counted.allocated_bytes);
    try std.testing.expectEqual(@as([*]const u8, &atlas.pixels), atlas.texels().ptr);
}

test "growable ImageAtlas takes three screenshots and keeps earlier entries byte-identical" {
    const gpa = std.testing.allocator;
    const sizes = [_][2]u16{ .{ 1664, 936 }, .{ 2016, 1400 }, .{ 3840, 2160 } };
    var shots: [sizes.len][]u8 = undefined;
    var made: usize = 0;
    defer for (shots[0..made]) |shot| gpa.free(shot);
    for (sizes) |size| {
        shots[made] = try coordinateImage(gpa, size[0], size[1]);
        made += 1;
    }
    const icon_a = try coordinateImage(gpa, 48, 48);
    defer gpa.free(icon_a);
    const icon_b = try coordinateImage(gpa, 508, 20);
    defer gpa.free(icon_b);

    var counted = std.testing.FailingAllocator.init(gpa, .{});
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    try atlas.initGrowable(counted.allocator());
    defer atlas.deinit();
    const idle = counted.allocated_bytes - counted.freed_bytes;

    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
    for (orders) |order| {
        const a = (try atlas.uploadRgba(48, 48, icon_a)).*;
        const b = (try atlas.uploadRgba(508, 20, icon_b)).*;
        try std.testing.expect(atlas.grown == null);
        for (order) |i| {
            const before = atlas.generation;
            const entries = atlas.entry_count;
            const entry = (try atlas.uploadRgba(sizes[i][0], sizes[i][1], shots[i])).*;
            try std.testing.expectEqual(sizes[i], .{ entry.w, entry.h });
            // One image stays one entry, and it is one new texture generation.
            try std.testing.expectEqual(entries + 1, atlas.entry_count);
            try std.testing.expect(atlas.generation != before);
            try std.testing.expect(std.math.isPowerOfTwo(atlas.width) and std.math.isPowerOfTwo(atlas.height));
            try std.testing.expectEqual(@as(usize, atlas.width) * atlas.height * 4, counted.allocated_bytes - counted.freed_bytes - idle);
        }
        try std.testing.expectEqual([2]u32{ 4096, 4096 }, .{ atlas.width, atlas.height });
        try expectResident(atlas, a, icon_a);
        try expectResident(atlas, b, icon_b);
        for (sizes, shots) |size, shot| {
            const again = (try atlas.uploadRgba(size[0], size[1], shot)).*;
            try expectResident(atlas, again, shot);
        }
        try std.testing.expectEqual(@as(u32, 5), atlas.entry_count);

        // Reset returns the memory and the first size.
        atlas.reset();
        try std.testing.expectEqual(idle, counted.allocated_bytes - counted.freed_bytes);
        try std.testing.expectEqual([2]u32{ 512, 512 }, .{ atlas.width, atlas.height });
        try std.testing.expect(std.mem.allEqual(u8, atlas.texels(), 0));
    }

    // Entries never move, so this order strands the space beside the first screenshot.
    const first = (try atlas.uploadRgba(sizes[0][0], sizes[0][1], shots[0])).*;
    const second = (try atlas.uploadRgba(sizes[2][0], sizes[2][1], shots[2])).*;
    try std.testing.expectError(error.ImageAtlasPixelsFull, atlas.uploadRgba(sizes[1][0], sizes[1][1], shots[1]));
    try expectResident(atlas, first, shots[0]);
    try expectResident(atlas, second, shots[2]);
}

test "growable ImageAtlas picks the smallest size that fits" {
    const gpa = std.testing.allocator;
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    try atlas.initGrowable(gpa);
    defer atlas.deinit();
    const Case = struct { image: [2]u16, atlas: [2]u32 };
    for ([_]Case{
        .{ .image = .{ 508, 508 }, .atlas = .{ 512, 512 } },
        .{ .image = .{ 509, 8 }, .atlas = .{ 1024, 512 } },
        .{ .image = .{ 8, 509 }, .atlas = .{ 512, 1024 } },
        .{ .image = .{ 1664, 936 }, .atlas = .{ 2048, 1024 } },
        .{ .image = .{ 2016, 1400 }, .atlas = .{ 2048, 2048 } },
        .{ .image = .{ 3840, 2160 }, .atlas = .{ 4096, 4096 } },
        // The last sizes have no room for a gutter, so they run to the texture edge.
        .{ .image = .{ 4093, 8 }, .atlas = .{ 4096, 512 } },
        .{ .image = .{ 4096, 8 }, .atlas = .{ 4096, 512 } },
        .{ .image = .{ 8, 4096 }, .atlas = .{ 512, 4096 } },
        .{ .image = .{ 4096, 4096 }, .atlas = .{ 4096, 4096 } },
    }) |case| {
        atlas.reset();
        const src = try coordinateImage(gpa, case.image[0], case.image[1]);
        defer gpa.free(src);
        const entry = (try atlas.uploadRgba(case.image[0], case.image[1], src)).*;
        try std.testing.expectEqual(case.atlas, .{ atlas.width, atlas.height });
        try expectResident(atlas, entry, src);
    }
}

test "growable ImageAtlas reuses the space beside finished shelves" {
    const gpa = std.testing.allocator;
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    try atlas.initGrowable(gpa);
    defer atlas.deinit();
    const Item = struct { size: [2]u16, at: [2]u16 };
    var kept: [5]struct { ImageEntry, []u8 } = undefined;
    var count: usize = 0;
    defer for (kept[0..count]) |k| gpa.free(k[1]);
    for ([_]Item{
        .{ .size = .{ 400, 200 }, .at = .{ 2, 2 } },
        .{ .size = .{ 300, 250 }, .at = .{ 2, 204 } },
        // These two widen the atlas, which extends both shelves to the right.
        .{ .size = .{ 500, 300 }, .at = .{ 304, 204 } },
        .{ .size = .{ 900, 100 }, .at = .{ 806, 204 } },
        .{ .size = .{ 600, 180 }, .at = .{ 404, 2 } },
    }) |item| {
        const src = try coordinateImage(gpa, item.size[0], item.size[1]);
        kept[count] = .{ undefined, src };
        count += 1;
        kept[count - 1][0] = (try atlas.uploadRgba(item.size[0], item.size[1], src)).*;
        const e = kept[count - 1][0];
        try std.testing.expectEqual(item.at, .{ e.x, e.y });
    }
    for (kept) |k| try expectResident(atlas, k[0], k[1]);
}

test "ImageAtlas rejects oversized, unplaceable and unallocatable images without touching entries" {
    const gpa = std.testing.allocator;
    var failing = std.testing.FailingAllocator.init(gpa, .{});
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    try atlas.initGrowable(failing.allocator());
    defer atlas.deinit();
    const icon = try coordinateImage(gpa, 40, 40);
    defer gpa.free(icon);
    const big = try coordinateImage(gpa, 4097, 600);
    defer gpa.free(big);
    const entry = (try atlas.uploadRgba(40, 40, icon)).*;

    // Once at 512x512 and once grown.
    for (0..2) |round| {
        const before = try gpa.create(ImageAtlas);
        defer gpa.destroy(before);
        before.* = atlas.*;
        try std.testing.expectError(error.ImageTooLarge, atlas.uploadRgba(4097, 600, big));
        try std.testing.expectError(error.ImageTooLarge, atlas.uploadRgba(600, 4097, big));
        try std.testing.expectError(error.ImageTooLarge, atlas.uploadRgba(65535, 65535, big));
        failing.fail_index = failing.alloc_index;
        try std.testing.expectError(error.OutOfMemory, atlas.uploadRgba(4000, 600, big[0 .. 4000 * 600 * 4]));
        failing.fail_index = std.math.maxInt(usize);
        // Fits an empty atlas, but not beside the icon.
        const tall = try gpa.alloc(u8, 4096 * 4096 * 4);
        defer gpa.free(tall);
        @memset(tall, 7);
        try std.testing.expectError(error.ImageAtlasPixelsFull, atlas.uploadRgba(4096, 4096, tall));

        try std.testing.expectEqual(before.grown, atlas.grown);
        try std.testing.expect(std.mem.eql(u8, &before.pixels, &atlas.pixels));
        try std.testing.expectEqual(before.generation, atlas.generation);
        try std.testing.expectEqual(before.entries, atlas.entries);
        try std.testing.expectEqual(
            .{ before.width, before.height, before.entry_count, before.shelf_x, before.shelf_y, before.shelf_h, before.closed_count },
            .{ atlas.width, atlas.height, atlas.entry_count, atlas.shelf_x, atlas.shelf_y, atlas.shelf_h, atlas.closed_count },
        );
        try expectResident(atlas, entry, icon);
        if (round == 0) _ = try atlas.uploadRgba(1000, 600, big[0 .. 1000 * 600 * 4]);
    }
}

test "a fixed ImageAtlas never grows, even where a growable one lived" {
    const gpa = std.testing.allocator;
    const atlas = try gpa.create(ImageAtlas);
    defer gpa.destroy(atlas);
    try atlas.initGrowable(gpa);
    const wide = try coordinateImage(gpa, 600, 4);
    defer gpa.free(wide);
    _ = try atlas.uploadRgba(600, 4, wide);
    atlas.deinit();

    atlas.reset();
    try std.testing.expectError(error.ImageTooLarge, atlas.uploadRgba(600, 4, wide));
    const page = try coordinateImage(gpa, 508, 508);
    defer gpa.free(page);
    _ = try atlas.uploadRgba(508, 508, page);
    try std.testing.expectError(error.ImageAtlasPixelsFull, atlas.uploadRgba(4, 4, page[0..64]));

    // A growable atlas survives reassignment and repeated initialization without leaking.
    try atlas.initGrowable(gpa);
    _ = try atlas.uploadRgba(600, 4, wide);
    atlas.* = .{};
    _ = try atlas.uploadRgba(600, 4, wide);
    try atlas.initGrowable(gpa);
    try std.testing.expectEqual(@as(u32, 512), atlas.width);
    atlas.deinit();
}
