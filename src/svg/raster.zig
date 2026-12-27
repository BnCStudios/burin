const std = @import("std");
const svg = @import("svg.zig");
const xml = @import("xml.zig");
const path = @import("path.zig");
const transform = @import("transform.zig");
const stroke = @import("stroke.zig");
const gradient_paint = @import("gradient_paint.zig");

const expandStroke = stroke.expandStroke;
const sampleGradient = gradient_paint.sampleGradient;

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Image) void {
        self.allocator.free(self.pixels);
    }

    pub fn getPixel(self: Image, x: u32, y: u32) svg.Color {
        if (x >= self.width or y >= self.height) return svg.Color.transparent;
        const idx = (@as(usize, y) * @as(usize, self.width) + @as(usize, x)) * 4;
        return .{
            .r = self.pixels[idx],
            .g = self.pixels[idx + 1],
            .b = self.pixels[idx + 2],
            .a = self.pixels[idx + 3],
        };
    }
};

pub const BBox = struct {
    min_x: f32,
    min_y: f32,
    max_x: f32,
    max_y: f32,

    pub fn width(self: BBox) f32 {
        return self.max_x - self.min_x;
    }

    pub fn height(self: BBox) f32 {
        return self.max_y - self.min_y;
    }
};

const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    dir: i32,
};

const Crossing = struct {
    x: f32,
    dir: i32,
};

/// One `clip-path` in force, with the user space of the element that set it.
const Clip = struct {
    id: []const u8,
    matrix: transform.Matrix,
    outer: ?*const Clip,
};

/// What can go wrong with a shape that is worth an error.
const ShapeError = error{ PointLimitExceeded, CommandLimitExceeded, OutOfMemory };

const RenderContext = struct {
    allocator: std.mem.Allocator,
    doc: *const svg.Document,
    image: *Image,
    limits: svg.Limits,
    cov_buf: []f32,
    edges: std.ArrayList(Edge) = .empty,
    crossings: std.ArrayList(Crossing) = .empty,
    use_stack: std.ArrayList(usize) = .empty,
    render_ops: usize = 0,
    work_left: u64,

    fn countOp(self: *RenderContext) error{RenderOpLimitExceeded}!void {
        if (self.render_ops >= self.limits.max_render_ops) return error.RenderOpLimitExceeded;
        self.render_ops += 1;
    }

    fn charge(self: *RenderContext, amount: u64) error{RenderWorkLimitExceeded}!void {
        if (amount > self.work_left) return error.RenderWorkLimitExceeded;
        self.work_left -= amount;
    }

    /// Attribute text is read again each time its element is drawn.
    fn chargeAttributes(self: *RenderContext, node: xml.Node) error{RenderWorkLimitExceeded}!void {
        var bytes: u64 = 0;
        for (node.attrs) |a| bytes +|= a.value.len;
        try self.charge(bytes *| 8);
    }

    pub fn deinit(self: *RenderContext) void {
        self.allocator.free(self.cov_buf);
        self.edges.deinit(self.allocator);
        self.crossings.deinit(self.allocator);
        self.use_stack.deinit(self.allocator);
    }
};

pub fn render(
    allocator: std.mem.Allocator,
    doc: *const svg.Document,
    out_width: ?u32,
    out_height: ?u32,
    limits: svg.Limits,
) svg.SvgError!Image {
    const w: u32 = out_width orelse @max(1, std.math.lossyCast(u32, @ceil(doc.width)));
    const h: u32 = out_height orelse @max(1, std.math.lossyCast(u32, @ceil(doc.height)));

    if (w == 0 or h == 0 or w > limits.max_width or h > limits.max_height) {
        return error.DimensionLimitExceeded;
    }

    const pixel_count = std.math.mul(usize, w, h) catch return error.DimensionLimitExceeded;
    if (pixel_count > limits.max_pixels) return error.DimensionLimitExceeded;
    const byte_count = std.math.mul(usize, pixel_count, 4) catch return error.DimensionLimitExceeded;
    const pixels = try allocator.alloc(u8, byte_count);
    errdefer allocator.free(pixels);
    @memset(pixels, 0);

    var image = Image{
        .width = w,
        .height = h,
        .pixels = pixels,
        .allocator = allocator,
    };

    const cov_buf = try allocator.alloc(f32, w);
    var ctx = RenderContext{
        .allocator = allocator,
        .doc = doc,
        .image = &image,
        .limits = limits,
        .cov_buf = cov_buf,
        .work_left = limits.max_raster_work,
    };
    defer ctx.deinit();

    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const root_matrix = if (doc.view_box) |vb|
        doc.preserve_aspect_ratio.computeMatrix(vb, fw, fh)
    else
        transform.Matrix.scale(fw / @max(1.0, doc.width), fh / @max(1.0, doc.height));

    const root_node = doc.xml_doc.nodes[doc.root_idx];
    const base_pres = svg.Presentation.inherit(.{}, root_node);
    const root_opacity = base_pres.opacity;
    const root_clip: Clip = .{ .id = base_pres.clip_path orelse "", .matrix = root_matrix, .outer = null };
    const clip: ?*const Clip = if (base_pres.clip_path != null) &root_clip else null;

    var child_opt = root_node.first_child;
    while (child_opt) |cidx| : (child_opt = doc.xml_doc.nodes[cidx].next_sibling) {
        try renderNode(&ctx, cidx, root_matrix, base_pres, root_opacity, clip, 0, 0);
    }

    return image;
}

fn renderNode(
    ctx: *RenderContext,
    node_idx: usize,
    parent_mat: transform.Matrix,
    parent_pres: svg.Presentation,
    parent_opacity: f32,
    outer_clip: ?*const Clip,
    depth: usize,
    use_depth: usize,
) svg.SvgError!void {
    if (depth > ctx.limits.max_depth) return error.DepthLimitExceeded;
    if (use_depth > ctx.limits.max_use_depth) return error.UseDepthExceeded;
    try ctx.countOp();

    const node = ctx.doc.xml_doc.nodes[node_idx];
    const tag = svg.localTag(node.tag);

    if (std.ascii.eqlIgnoreCase(tag, "defs") or
        std.ascii.eqlIgnoreCase(tag, "clipPath") or
        std.ascii.eqlIgnoreCase(tag, "linearGradient") or
        std.ascii.eqlIgnoreCase(tag, "radialGradient") or
        std.ascii.eqlIgnoreCase(tag, "stop") or
        std.ascii.eqlIgnoreCase(tag, "title") or
        std.ascii.eqlIgnoreCase(tag, "desc") or
        std.ascii.eqlIgnoreCase(tag, "metadata"))
    {
        return;
    }

    try ctx.chargeAttributes(node);

    const local_mat = if (node.getAttr("transform")) |t|
        transform.Matrix.parseList(t)
    else
        transform.Matrix.identity;
    const mat = parent_mat.multiply(local_mat);
    const pres = svg.Presentation.inherit(parent_pres, node);
    const opacity = std.math.clamp(parent_opacity * pres.opacity, 0.0, 1.0);
    const viewport = ctx.doc.viewport();
    const is_use = std.ascii.eqlIgnoreCase(tag, "use");
    // `x` and `y` of a `use` belong to its own user space, and so to its clip path.
    const user_mat = if (is_use) mat.multiply(transform.Matrix.translate(
        attrLength(node, "x", viewport.width),
        attrLength(node, "y", viewport.height),
    )) else mat;
    var own_clip: Clip = undefined;
    var active_clip = outer_clip;
    if (pres.clip_path) |id| {
        own_clip = .{ .id = id, .matrix = user_mat, .outer = outer_clip };
        active_clip = &own_clip;
    }

    if (std.ascii.eqlIgnoreCase(tag, "g") or std.ascii.eqlIgnoreCase(tag, "svg")) {
        var child_opt = node.first_child;
        while (child_opt) |cidx| : (child_opt = ctx.doc.xml_doc.nodes[cidx].next_sibling) {
            try renderNode(ctx, cidx, mat, pres, opacity, active_clip, depth + 1, use_depth);
        }
        return;
    }

    if (is_use) {
        const href = node.getAttr("href") orelse node.getAttr("xlink:href") orelse return;
        if (href.len < 2 or href[0] != '#') return;
        const target_idx = ctx.doc.getNodeById(href[1..]) orelse return;
        for (ctx.use_stack.items) |active| {
            if (active == target_idx) return error.UseCycleDetected;
        }
        try ctx.use_stack.append(ctx.allocator, target_idx);
        defer _ = ctx.use_stack.pop();

        try renderNode(ctx, target_idx, user_mat, pres, opacity, active_clip, depth + 1, use_depth + 1);
        return;
    }

    const subpaths = (try buildShapeSubpaths(ctx.allocator, node, viewport, ctx.limits.pathLimits())) orelse return;
    defer path.freeSubpaths(ctx.allocator, subpaths);
    if (subpaths.len == 0) return;

    const clip_mask: ?[]u8 = if (active_clip) |c|
        try buildClipMask(ctx, c)
    else
        null;
    defer if (clip_mask) |m| ctx.allocator.free(m);

    const bbox = computeLocalBBox(subpaths);

    // Fill pass
    if (pres.fill != .none and opacity * pres.fill_opacity > 0.0) {
        try rasterizeSubpaths(
            ctx,
            subpaths,
            mat,
            pres.fill_rule,
            pres.fill,
            opacity * pres.fill_opacity,
            bbox,
            clip_mask,
        );
    }

    // Stroke pass
    if (pres.stroke != .none and pres.stroke_width > 0.0 and opacity * pres.stroke_opacity > 0.0) {
        const stroked = try expandStroke(ctx.allocator, subpaths, pres, ctx.limits.pathLimits());
        defer path.freeSubpaths(ctx.allocator, stroked);
        if (stroked.len > 0) {
            try rasterizeSubpaths(
                ctx,
                stroked,
                mat,
                .nonzero,
                pres.stroke,
                opacity * pres.stroke_opacity,
                bbox,
                clip_mask,
            );
        }
    }
}

/// The outline of a shape element, or null for anything else. Data that cannot be
/// read draws nothing; data over a limit is an error.
fn buildShapeSubpaths(
    allocator: std.mem.Allocator,
    node: xml.Node,
    viewport: svg.Size,
    plimits: path.PathLimits,
) ShapeError!?[]path.Subpath {
    return shapeSubpaths(allocator, node, viewport, plimits) catch |err| switch (err) {
        error.InvalidPath => null,
        error.PointLimitExceeded, error.CommandLimitExceeded, error.OutOfMemory => |e| e,
    };
}

fn shapeSubpaths(
    allocator: std.mem.Allocator,
    node: xml.Node,
    viewport: svg.Size,
    plimits: path.PathLimits,
) path.PathError!?[]path.Subpath {
    const tag = svg.localTag(node.tag);
    const w = viewport.width;
    const h = viewport.height;
    if (std.ascii.eqlIgnoreCase(tag, "path")) {
        const d = node.getAttr("d") orelse return null;
        return try path.parsePathData(allocator, d, plimits);
    }
    if (std.ascii.eqlIgnoreCase(tag, "rect")) {
        return try path.buildRect(
            allocator,
            attrLength(node, "x", w),
            attrLength(node, "y", h),
            attrLength(node, "width", w),
            attrLength(node, "height", h),
            attrLength(node, "rx", w),
            attrLength(node, "ry", h),
            plimits,
        );
    }
    if (std.ascii.eqlIgnoreCase(tag, "circle")) {
        // SVG's reference for a length with no direction: the diagonal over root two.
        const diagonal = @sqrt((w * w + h * h) * 0.5);
        const cx = attrLength(node, "cx", w);
        const cy = attrLength(node, "cy", h);
        const r = attrLength(node, "r", diagonal);
        return try path.buildEllipse(allocator, cx, cy, r, r, plimits);
    }
    if (std.ascii.eqlIgnoreCase(tag, "ellipse")) {
        return try path.buildEllipse(
            allocator,
            attrLength(node, "cx", w),
            attrLength(node, "cy", h),
            attrLength(node, "rx", w),
            attrLength(node, "ry", h),
            plimits,
        );
    }
    if (std.ascii.eqlIgnoreCase(tag, "line")) {
        return try path.buildLine(
            allocator,
            attrLength(node, "x1", w),
            attrLength(node, "y1", h),
            attrLength(node, "x2", w),
            attrLength(node, "y2", h),
            plimits,
        );
    }
    if (std.ascii.eqlIgnoreCase(tag, "polyline")) {
        const pts = node.getAttr("points") orelse return null;
        return try path.buildPoly(allocator, pts, false, plimits);
    }
    if (std.ascii.eqlIgnoreCase(tag, "polygon")) {
        const pts = node.getAttr("points") orelse return null;
        return try path.buildPoly(allocator, pts, true, plimits);
    }
    return null;
}

/// The coverage left by every clip path in the chain, or null if none of them exists.
fn buildClipMask(ctx: *RenderContext, clip: *const Clip) !?[]u8 {
    var mask: ?[]u8 = null;
    errdefer if (mask) |m| ctx.allocator.free(m);

    var link: ?*const Clip = clip;
    while (link) |c| : (link = c.outer) {
        const next = (try buildOneClipMask(ctx, c.id, c.matrix)) orelse continue;
        if (mask) |m| {
            defer ctx.allocator.free(next);
            for (m, next) |*kept, value| {
                kept.* = @intCast((@as(u16, kept.*) * value + 127) / 255);
            }
        } else {
            mask = next;
        }
    }
    return mask;
}

fn buildOneClipMask(ctx: *RenderContext, clip_id: []const u8, mat: transform.Matrix) !?[]u8 {
    const clip_idx = ctx.doc.getNodeById(clip_id) orelse return null;
    const clip_node = ctx.doc.xml_doc.nodes[clip_idx];
    if (!std.ascii.eqlIgnoreCase(svg.localTag(clip_node.tag), "clipPath")) return null;

    const w = ctx.image.width;
    const h = ctx.image.height;
    try ctx.charge(@as(u64, w) *| h);
    const mask = try ctx.allocator.alloc(u8, @as(usize, w) * @as(usize, h));
    errdefer ctx.allocator.free(mask);
    @memset(mask, 0);

    const mask_pixels = try ctx.allocator.alloc(u8, @as(usize, w) * @as(usize, h) * 4);
    defer ctx.allocator.free(mask_pixels);
    @memset(mask_pixels, 0);

    var mask_img = Image{
        .width = w,
        .height = h,
        .pixels = mask_pixels,
        .allocator = ctx.allocator,
    };

    const orig_img = ctx.image;
    ctx.image = &mask_img;
    defer ctx.image = orig_img;

    try ctx.chargeAttributes(clip_node);
    const clip_mat = if (clip_node.getAttr("transform")) |t|
        mat.multiply(transform.Matrix.parseList(t))
    else
        mat;

    var child_opt = clip_node.first_child;
    while (child_opt) |cidx| : (child_opt = ctx.doc.xml_doc.nodes[cidx].next_sibling) {
        try ctx.countOp();
        const cnode = ctx.doc.xml_doc.nodes[cidx];
        try ctx.chargeAttributes(cnode);
        const cmat = if (cnode.getAttr("transform")) |t|
            clip_mat.multiply(transform.Matrix.parseList(t))
        else
            clip_mat;
        const sp = (try buildShapeSubpaths(ctx.allocator, cnode, ctx.doc.viewport(), ctx.limits.pathLimits())) orelse continue;
        defer path.freeSubpaths(ctx.allocator, sp);
        if (sp.len == 0) continue;
        const bbox = computeLocalBBox(sp);
        try rasterizeSubpaths(
            ctx,
            sp,
            cmat,
            .nonzero,
            .{ .color = svg.Color.white },
            1.0,
            bbox,
            null,
        );
    }

    var idx: usize = 0;
    while (idx < mask.len) : (idx += 1) {
        mask[idx] = mask_pixels[idx * 4 + 3];
    }
    return mask;
}

fn rasterizeSubpaths(
    ctx: *RenderContext,
    subpaths: []const path.Subpath,
    mat: transform.Matrix,
    fill_rule: svg.FillRule,
    paint: svg.Paint,
    opacity: f32,
    local_bbox: ?BBox,
    clip_mask: ?[]const u8,
) !void {
    ctx.edges.clearRetainingCapacity();

    var min_y: f32 = std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);

    for (subpaths) |sp| {
        if (sp.points.len < 2) continue;
        // Filling closes every subpath, as SVG requires.
        var i: usize = 0;
        while (i < sp.points.len) : (i += 1) {
            const p0 = mat.apply(sp.points[i]);
            const p1 = mat.apply(sp.points[(i + 1) % sp.points.len]);
            if (@abs(p1.y - p0.y) < 1e-6) continue;
            if (p0.y < p1.y) {
                try ctx.edges.append(ctx.allocator, .{ .x0 = p0.x, .y0 = p0.y, .x1 = p1.x, .y1 = p1.y, .dir = 1 });
                min_y = @min(min_y, p0.y);
                max_y = @max(max_y, p1.y);
            } else {
                try ctx.edges.append(ctx.allocator, .{ .x0 = p1.x, .y0 = p1.y, .x1 = p0.x, .y1 = p0.y, .dir = -1 });
                min_y = @min(min_y, p1.y);
                max_y = @max(max_y, p0.y);
            }
        }
    }

    if (ctx.edges.items.len == 0) return;

    const w: usize = ctx.image.width;
    const h: usize = ctx.image.height;
    const fw: f32 = @floatFromInt(w);

    const y_start = toRow(@floor(min_y), h);
    const y_end = toRow(@ceil(max_y), h);
    try ctx.charge(ctx.edges.items.len);
    if (y_start >= y_end) return;
    try ctx.charge(@as(u64, y_end - y_start) *| (@as(u64, w) +| @as(u64, ctx.edges.items.len) *| 4));

    const inv_mat = mat.inverse();
    const grad: ?svg.Gradient = switch (paint) {
        .url => |id| ctx.doc.getGradient(id),
        else => null,
    };
    const solid_color: svg.Color = switch (paint) {
        .color => |c| c,
        .url => svg.Color.transparent,
        .none => return,
    };
    if (paint == .url and (grad == null or grad.?.stops.len == 0)) return;

    const sub_samples: usize = 4;
    const sub_weight: f32 = 1.0 / @as(f32, @floatFromInt(sub_samples));

    var y = y_start;
    while (y < y_end) : (y += 1) {
        @memset(ctx.cov_buf, 0.0);

        var sy_idx: usize = 0;
        while (sy_idx < sub_samples) : (sy_idx += 1) {
            const sy = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(sy_idx)) + 0.5) * sub_weight;
            ctx.crossings.clearRetainingCapacity();

            for (ctx.edges.items) |e| {
                if (sy >= e.y0 and sy < e.y1) {
                    const t = (sy - e.y0) / (e.y1 - e.y0);
                    // Within the picture, so that huge numbers cannot become ones without an order.
                    const x = clampToRow(e.x0 + (e.x1 - e.x0) * t, fw);
                    try ctx.crossings.append(ctx.allocator, .{ .x = x, .dir = e.dir });
                }
            }

            if (ctx.crossings.items.len < 2) continue;
            std.mem.sort(Crossing, ctx.crossings.items, {}, struct {
                fn lessThan(_: void, a: Crossing, b: Crossing) bool {
                    return a.x < b.x;
                }
            }.lessThan);

            var winding: i32 = 0;
            var ci: usize = 0;
            while (ci + 1 < ctx.crossings.items.len) : (ci += 1) {
                winding += ctx.crossings.items[ci].dir;
                const inside = switch (fill_rule) {
                    .nonzero => winding != 0,
                    .evenodd => (@mod(winding, 2) != 0),
                };
                if (!inside) continue;

                const x0 = ctx.crossings.items[ci].x;
                const x1 = ctx.crossings.items[ci + 1].x;
                if (x1 <= x0) continue;

                const ix0: usize = @intFromFloat(@floor(x0));
                const ix1: usize = @intFromFloat(@floor(x1));
                if (ix0 >= w) continue;

                if (ix0 == ix1) {
                    ctx.cov_buf[ix0] += (x1 - x0) * sub_weight;
                } else {
                    ctx.cov_buf[ix0] += (@as(f32, @floatFromInt(ix0 + 1)) - x0) * sub_weight;
                    var ix = ix0 + 1;
                    const stop_ix = @min(ix1, w);
                    while (ix < stop_ix) : (ix += 1) {
                        ctx.cov_buf[ix] += sub_weight;
                    }
                    if (ix1 < w) {
                        ctx.cov_buf[ix1] += (x1 - @as(f32, @floatFromInt(ix1))) * sub_weight;
                    }
                }
            }
        }

        const row_off = y * w;
        const py = @as(f32, @floatFromInt(y)) + 0.5;
        var x: usize = 0;
        while (x < w) : (x += 1) {
            var cov = std.math.clamp(ctx.cov_buf[x], 0.0, 1.0);
            if (cov <= 1e-4) continue;
            if (clip_mask) |cm| {
                cov *= @as(f32, @floatFromInt(cm[row_off + x])) / 255.0;
                if (cov <= 1e-4) continue;
            }

            const sample_color = if (grad) |g|
                sampleGradient(g, @as(f32, @floatFromInt(x)) + 0.5, py, inv_mat, local_bbox)
            else
                solid_color;

            blendPixel(ctx.image.pixels, (row_off + x) * 4, sample_color, cov * opacity);
        }
    }
}

fn toRow(value: f32, rows: usize) usize {
    if (!(value > 0.0)) return 0;
    if (value >= @as(f32, @floatFromInt(rows))) return rows;
    return @intFromFloat(value);
}

/// `value` within 0..`width`. What has no order goes to the right edge.
fn clampToRow(value: f32, width: f32) f32 {
    if (!(value < width)) return width;
    return if (value > 0.0) value else 0.0;
}

fn blendPixel(pixels: []u8, off: usize, src: svg.Color, factor: f32) void {
    const sa = (@as(f32, @floatFromInt(src.a)) / 255.0) * std.math.clamp(factor, 0.0, 1.0);
    if (sa <= 1e-4) return;

    const sr = @as(f32, @floatFromInt(src.r)) / 255.0;
    const sg = @as(f32, @floatFromInt(src.g)) / 255.0;
    const sb = @as(f32, @floatFromInt(src.b)) / 255.0;

    const da = @as(f32, @floatFromInt(pixels[off + 3])) / 255.0;
    const dr = @as(f32, @floatFromInt(pixels[off])) / 255.0;
    const dg = @as(f32, @floatFromInt(pixels[off + 1])) / 255.0;
    const db = @as(f32, @floatFromInt(pixels[off + 2])) / 255.0;

    const out_a = sa + da * (1.0 - sa);
    if (out_a <= 1e-5) {
        pixels[off] = 0;
        pixels[off + 1] = 0;
        pixels[off + 2] = 0;
        pixels[off + 3] = 0;
        return;
    }

    const out_r = (sr * sa + dr * da * (1.0 - sa)) / out_a;
    const out_g = (sg * sa + dg * da * (1.0 - sa)) / out_a;
    const out_b = (sb * sa + db * da * (1.0 - sa)) / out_a;

    pixels[off] = svg.toByte(out_r * 255.0);
    pixels[off + 1] = svg.toByte(out_g * 255.0);
    pixels[off + 2] = svg.toByte(out_b * 255.0);
    pixels[off + 3] = svg.toByte(out_a * 255.0);
}

fn computeLocalBBox(subpaths: []const path.Subpath) ?BBox {
    var found = false;
    var bb = BBox{
        .min_x = std.math.inf(f32),
        .min_y = std.math.inf(f32),
        .max_x = -std.math.inf(f32),
        .max_y = -std.math.inf(f32),
    };
    for (subpaths) |sp| {
        for (sp.points) |p| {
            found = true;
            bb.min_x = @min(bb.min_x, p.x);
            bb.min_y = @min(bb.min_y, p.y);
            bb.max_x = @max(bb.max_x, p.x);
            bb.max_y = @max(bb.max_y, p.y);
        }
    }
    return if (found) bb else null;
}

/// A geometry attribute, zero when absent; `%` is a share of `reference`.
fn attrLength(node: xml.Node, name: []const u8, reference: f32) f32 {
    const raw = node.getAttr(name) orelse return 0.0;
    return svg.parseLengthOf(raw, reference) orelse 0.0;
}
