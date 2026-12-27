//! Where an image goes in its box: CSS `object-fit` and `object-position`, and
//! the `image-rendering` choice of filter.
//!
//! Positions are typed values. The parsers here read keywords, `px` and `%`;
//! a caller that has other units resolves them and builds a `Position2D`.

const std = @import("std");

/// What CSS counts as white space.
const css_space = " \t\r\n\x0c";

pub const ImageRendering = enum(u8) {
    auto,
    pixelated,
    crisp_edges,

    pub fn isNearest(self: ImageRendering) bool {
        return self == .pixelated or self == .crisp_edges;
    }
};

pub fn parseImageRendering(raw: []const u8) ImageRendering {
    const s = std.mem.trim(u8, raw, css_space);
    if (std.ascii.eqlIgnoreCase(s, "pixelated")) return .pixelated;
    if (std.ascii.eqlIgnoreCase(s, "crisp-edges")) return .crisp_edges;
    return .auto;
}

pub const ObjectFit = enum(u8) {
    fill,
    contain,
    cover,
    none,
    scale_down,
};

pub fn parseObjectFit(raw: []const u8) ObjectFit {
    const s = std.mem.trim(u8, raw, css_space);
    if (std.ascii.eqlIgnoreCase(s, "contain")) return .contain;
    if (std.ascii.eqlIgnoreCase(s, "cover")) return .cover;
    if (std.ascii.eqlIgnoreCase(s, "none")) return .none;
    if (std.ascii.eqlIgnoreCase(s, "scale-down")) return .scale_down;
    return .fill;
}

pub const Offset = struct { x: f32, y: f32 };

/// A position along each axis: a share of the free space plus a length.
/// `x_pct` and `y_pct` are fractions, so `0.5` is CSS `50%`.
pub const Position2D = struct {
    x_pct: f32 = 0.0,
    x_px: f32 = 0.0,
    y_pct: f32 = 0.0,
    y_px: f32 = 0.0,

    pub const center: Position2D = .{ .x_pct = 0.5, .y_pct = 0.5 };
    pub const top_left: Position2D = .{ .x_pct = 0.0, .y_pct = 0.0 };

    /// Where the item starts, from the start of the container.
    pub fn resolve(self: Position2D, container_w: f32, container_h: f32, item_w: f32, item_h: f32) Offset {
        return .{
            .x = (container_w - item_w) * self.x_pct + self.x_px,
            .y = (container_h - item_h) * self.y_pct + self.y_px,
        };
    }
};

/// Reads one or two position values: the keywords, `px`, `%` and a bare `0`.
/// Anything else gives `default_pos`. Values after the second are ignored.
pub fn parsePosition2D(raw: []const u8, default_pos: Position2D) Position2D {
    var it = std.mem.tokenizeAny(u8, raw, css_space);
    var t0 = it.next() orelse return default_pos;
    var t1 = it.next() orelse {
        if (std.ascii.eqlIgnoreCase(t0, "center")) return Position2D.center;
        if (std.ascii.eqlIgnoreCase(t0, "left")) return .{ .x_pct = 0.0, .y_pct = 0.5 };
        if (std.ascii.eqlIgnoreCase(t0, "right")) return .{ .x_pct = 1.0, .y_pct = 0.5 };
        if (std.ascii.eqlIgnoreCase(t0, "top")) return .{ .x_pct = 0.5, .y_pct = 0.0 };
        if (std.ascii.eqlIgnoreCase(t0, "bottom")) return .{ .x_pct = 0.5, .y_pct = 1.0 };
        const x = parsePosCoord(t0, true) orelse return default_pos;
        return .{ .x_pct = x.pct, .x_px = x.px, .y_pct = 0.5, .y_px = 0.0 };
    };

    // Keywords name their axis, so `top left` and `center left` are read in the
    // other order.
    const center0 = std.ascii.eqlIgnoreCase(t0, "center");
    const center1 = std.ascii.eqlIgnoreCase(t1, "center");
    const t0_is_y = std.ascii.eqlIgnoreCase(t0, "top") or std.ascii.eqlIgnoreCase(t0, "bottom");
    const t1_is_x = std.ascii.eqlIgnoreCase(t1, "left") or std.ascii.eqlIgnoreCase(t1, "right");
    if ((t0_is_y and (t1_is_x or center1)) or (center0 and t1_is_x)) {
        std.mem.swap([]const u8, &t0, &t1);
    }

    const x = parsePosCoord(t0, true) orelse return default_pos;
    const y = parsePosCoord(t1, false) orelse return default_pos;
    return .{ .x_pct = x.pct, .x_px = x.px, .y_pct = y.pct, .y_px = y.px };
}

const Coord = struct { pct: f32 = 0.0, px: f32 = 0.0 };

fn parsePosCoord(tok: []const u8, is_x: bool) ?Coord {
    if (std.ascii.eqlIgnoreCase(tok, "center")) return .{ .pct = 0.5 };
    if (is_x) {
        if (std.ascii.eqlIgnoreCase(tok, "left")) return .{ .pct = 0.0 };
        if (std.ascii.eqlIgnoreCase(tok, "right")) return .{ .pct = 1.0 };
    } else {
        if (std.ascii.eqlIgnoreCase(tok, "top")) return .{ .pct = 0.0 };
        if (std.ascii.eqlIgnoreCase(tok, "bottom")) return .{ .pct = 1.0 };
    }
    const end = numberEnd(tok);
    const value = std.fmt.parseFloat(f32, tok[0..end]) catch return null;
    if (!std.math.isFinite(value)) return null;
    const unit = tok[end..];
    if (std.mem.eql(u8, unit, "%")) return .{ .pct = value * 0.01 };
    if (std.ascii.eqlIgnoreCase(unit, "px")) return .{ .px = value };
    if (unit.len == 0 and value == 0.0) return .{};
    return null;
}

/// The length of the CSS number that `tok` starts with, or 0. This is narrower
/// than what `std.fmt.parseFloat` accepts.
fn numberEnd(tok: []const u8) usize {
    var i: usize = 0;
    if (i < tok.len and (tok[i] == '+' or tok[i] == '-')) i += 1;
    const whole = digitsEnd(tok, i);
    var end = whole;
    if (whole < tok.len and tok[whole] == '.') {
        const fraction = digitsEnd(tok, whole + 1);
        if (fraction > whole + 1) end = fraction;
    }
    if (end == i) return 0;
    if (end < tok.len and (tok[end] == 'e' or tok[end] == 'E')) {
        var j = end + 1;
        if (j < tok.len and (tok[j] == '+' or tok[j] == '-')) j += 1;
        const exponent = digitsEnd(tok, j);
        if (exponent > j) end = exponent;
    }
    return end;
}

fn digitsEnd(tok: []const u8, from: usize) usize {
    var i = from;
    while (i < tok.len and std.ascii.isDigit(tok[i])) i += 1;
    return i;
}

pub const Rect = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    w: f32 = 0.0,
    h: f32 = 0.0,

    /// Nothing to draw.
    pub const empty: Rect = .{};

    fn isFinite(self: Rect) bool {
        return std.math.isFinite(self.x) and std.math.isFinite(self.y) and
            std.math.isFinite(self.w) and std.math.isFinite(self.h);
    }
};

/// The rectangle that an image of `img_w` by `img_h` is drawn into, for the
/// content box `box`. It can reach outside `box`, which the caller clips to.
///
/// The result is always finite. It is `Rect.empty` when an input is not finite
/// or the result would overflow. A box or image with no area gives `box`.
pub fn placeObjectFit(
    box: Rect,
    img_w: f32,
    img_h: f32,
    fit: ObjectFit,
    pos: Position2D,
) Rect {
    if (!box.isFinite() or !std.math.isFinite(img_w) or !std.math.isFinite(img_h)) return Rect.empty;
    if (img_w <= 0.0 or img_h <= 0.0 or box.w <= 0.0 or box.h <= 0.0) return box;

    var draw_w = box.w;
    var draw_h = box.h;

    switch (fit) {
        .fill => {},
        .contain => {
            const scale = @min(box.w / img_w, box.h / img_h);
            draw_w = img_w * scale;
            draw_h = img_h * scale;
        },
        .cover => {
            const scale = @max(box.w / img_w, box.h / img_h);
            draw_w = img_w * scale;
            draw_h = img_h * scale;
        },
        .none => {
            draw_w = img_w;
            draw_h = img_h;
        },
        .scale_down => {
            const contain_scale = @min(box.w / img_w, box.h / img_h);
            const scale = @min(1.0, contain_scale);
            draw_w = img_w * scale;
            draw_h = img_h * scale;
        },
    }

    const off = pos.resolve(box.w, box.h, draw_w, draw_h);
    const placed: Rect = .{
        .x = box.x + off.x,
        .y = box.y + off.y,
        .w = draw_w,
        .h = draw_h,
    };
    return if (placed.isFinite()) placed else Rect.empty;
}
