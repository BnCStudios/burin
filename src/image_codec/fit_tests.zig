//! `object-fit` and `object-position`.

const std = @import("std");
const codec = @import("root.zig");

const t = std.testing;
const fit = codec.image_fit;
const Rect = codec.Rect;
const Position2D = codec.Position2D;
const ObjectFit = codec.ObjectFit;

const box: Rect = .{ .x = 10, .y = 20, .w = 200, .h = 100 };

fn expectPlaced(want: Rect, img_w: f32, img_h: f32, mode: ObjectFit, pos: Position2D) !void {
    try t.expectEqual(want, codec.placeObjectFit(box, img_w, img_h, mode, pos));
}

test "object-fit fill stretches to the box" {
    try expectPlaced(box, 50, 50, .fill, .center);
    try expectPlaced(box, 1000, 10, .fill, .top_left);
}

test "object-fit contain keeps the whole image inside" {
    try expectPlaced(.{ .x = 60, .y = 20, .w = 100, .h = 100 }, 50, 50, .contain, .center);
    try expectPlaced(.{ .x = 10, .y = 45, .w = 200, .h = 50 }, 400, 100, .contain, .center);
    try expectPlaced(.{ .x = 10, .y = 20, .w = 100, .h = 100 }, 50, 50, .contain, .top_left);
}

test "object-fit cover fills the box and overflows one side" {
    try expectPlaced(.{ .x = 10, .y = -30, .w = 200, .h = 200 }, 50, 50, .cover, .center);
    try expectPlaced(.{ .x = -90, .y = 20, .w = 400, .h = 100 }, 400, 100, .cover, .center);
    try expectPlaced(.{ .x = 10, .y = 20, .w = 200, .h = 200 }, 50, 50, .cover, .top_left);
}

test "object-fit none keeps the image size" {
    try expectPlaced(.{ .x = 85, .y = 45, .w = 50, .h = 50 }, 50, 50, .none, .center);
    try expectPlaced(.{ .x = -90, .y = -30, .w = 400, .h = 200 }, 400, 200, .none, .center);
}

test "object-fit scale-down takes the smaller of none and contain" {
    try expectPlaced(.{ .x = 85, .y = 45, .w = 50, .h = 50 }, 50, 50, .scale_down, .center);
    try expectPlaced(.{ .x = 10, .y = 20, .w = 200, .h = 100 }, 400, 200, .scale_down, .center);
    try expectPlaced(.{ .x = 60, .y = 20, .w = 100, .h = 100 }, 300, 300, .scale_down, .center);
}

test "object-position shares the free space and adds a length" {
    const pos: Position2D = .{ .x_pct = 1.0, .x_px = -5, .y_pct = 0.25, .y_px = 3 };
    try expectPlaced(.{ .x = 155, .y = 35.5, .w = 50, .h = 50 }, 50, 50, .none, pos);
    const off = pos.resolve(200, 100, 50, 50);
    try t.expectEqual(codec.image_fit.Offset{ .x = 145, .y = 15.5 }, off);
}

test "object-fit and image-rendering keywords parse" {
    try t.expectEqual(ObjectFit.contain, fit.parseObjectFit(" Contain\t"));
    try t.expectEqual(ObjectFit.cover, fit.parseObjectFit("cover"));
    try t.expectEqual(ObjectFit.none, fit.parseObjectFit("NONE\n"));
    try t.expectEqual(ObjectFit.scale_down, fit.parseObjectFit("\x0cscale-down"));
    try t.expectEqual(ObjectFit.fill, fit.parseObjectFit("fill"));
    try t.expectEqual(ObjectFit.fill, fit.parseObjectFit("sideways"));
    try t.expectEqual(ObjectFit.fill, fit.parseObjectFit(""));

    try t.expectEqual(codec.ImageRendering.pixelated, fit.parseImageRendering(" PIXELATED "));
    try t.expectEqual(codec.ImageRendering.crisp_edges, fit.parseImageRendering("crisp-edges"));
    try t.expectEqual(codec.ImageRendering.auto, fit.parseImageRendering("smooth"));
    try t.expect(codec.ImageRendering.pixelated.isNearest());
    try t.expect(codec.ImageRendering.crisp_edges.isNearest());
    try t.expect(!codec.ImageRendering.auto.isNearest());
}

test "object-position parses keywords, px and percentages" {
    const fallback: Position2D = .{ .x_px = -7, .y_px = -9 };
    const cases = [_]struct { []const u8, Position2D }{
        .{ "center", .center },
        .{ "left", .{ .x_pct = 0, .y_pct = 0.5 } },
        .{ "right", .{ .x_pct = 1, .y_pct = 0.5 } },
        .{ "TOP", .{ .x_pct = 0.5, .y_pct = 0 } },
        .{ "bottom", .{ .x_pct = 0.5, .y_pct = 1 } },
        .{ "25%", .{ .x_pct = 0.25, .y_pct = 0.5 } },
        .{ "12px", .{ .x_px = 12, .y_pct = 0.5 } },
        .{ "0", .{ .y_pct = 0.5 } },
        .{ "left top", .top_left },
        .{ "top left", .top_left },
        .{ "bottom right", .{ .x_pct = 1, .y_pct = 1 } },
        .{ "top center", .{ .x_pct = 0.5, .y_pct = 0 } },
        .{ "center top", .{ .x_pct = 0.5, .y_pct = 0 } },
        .{ " 10PX\n50% ", .{ .x_px = 10, .y_pct = 0.5 } },
        .{ "-4.5px +.5px", .{ .x_px = -4.5, .y_px = 0.5 } },
        .{ "1e1px 2E+1%", .{ .x_px = 10, .y_pct = @as(f32, 20) * 0.01 } },
        .{ "left 30px", .{ .y_px = 30 } },
        // Only the first two values are read.
        .{ "right bottom 5px", .{ .x_pct = 1, .y_pct = 1 } },
    };
    for (cases) |case| {
        try t.expectEqual(case[1], fit.parsePosition2D(case[0], fallback));
    }
}

test "object-position center may come before left or right" {
    const fallback: Position2D = .{ .x_px = -7, .y_px = -9 };
    try t.expectEqual(Position2D{ .x_pct = 0, .y_pct = 0.5 }, fit.parsePosition2D("center left", fallback));
    try t.expectEqual(Position2D{ .x_pct = 1, .y_pct = 0.5 }, fit.parsePosition2D("center right", fallback));
}

test "object-position gives the default for what it cannot read" {
    const fallback: Position2D = .{ .x_px = -7, .y_px = -9 };
    const bad = [_][]const u8{
        "",          "  ",    "middle",   "10",        "10 20",      "10em",
        "1vw 2vh",   "nanpx", "infpx",    "inf%",      "1e999px",    "0x10px",
        "1_000px",   "px",    "%",        "+px",       "1.px",       ".px",
        "1epx",      "10px%", "top 10px", "10px left", "left right", "top bottom",
        "calc(1px)",
    };
    for (bad) |raw| {
        try t.expectEqual(fallback, fit.parsePosition2D(raw, fallback));
    }
}

test "object-position survives any short input" {
    var prng: std.Random.DefaultPrng = .init(0x0b1ec7);
    const random = prng.random();
    const alphabet = "0123456789.+-eEpxPX% \tcentrlfighbom(),";
    var buf: [24]u8 = undefined;
    for (0..20_000) |_| {
        const len = random.uintAtMost(usize, buf.len);
        for (buf[0..len]) |*c| c.* = alphabet[random.uintLessThan(usize, alphabet.len)];
        const pos = fit.parsePosition2D(buf[0..len], .center);
        for ([_]f32{ pos.x_pct, pos.x_px, pos.y_pct, pos.y_px }) |v| {
            try t.expect(std.math.isFinite(v));
        }
    }
}

test "object-fit extreme and non-finite sizes give finite rectangles" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const values = [_]f32{
        nan,  inf,   -inf,  std.math.floatMax(f32), -std.math.floatMax(f32),
        1e30, 1e-30, 1e-45, 0.0,                    -0.0,
        -1.0, 1.0,   100.0,
    };
    const positions = [_]Position2D{
        .center,
        .{ .x_pct = nan, .y_px = inf },
        .{ .x_px = std.math.floatMax(f32), .y_pct = -std.math.floatMax(f32) },
    };
    for (std.enums.values(ObjectFit)) |mode| {
        for (positions) |pos| {
            for (values) |bw| {
                for (values) |iw| {
                    for (values) |ih| {
                        const r = codec.placeObjectFit(.{ .w = bw, .h = 100 }, iw, ih, mode, pos);
                        const r2 = codec.placeObjectFit(.{ .x = bw, .y = iw, .w = 100, .h = ih }, 3, 4, mode, pos);
                        for ([_]Rect{ r, r2 }) |out| {
                            for ([_]f32{ out.x, out.y, out.w, out.h }) |v| {
                                try t.expect(std.math.isFinite(v));
                            }
                        }
                    }
                }
            }
        }
    }
}

test "object-fit non-finite inputs draw nothing and empty sizes keep the box" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for (std.enums.values(ObjectFit)) |mode| {
        try t.expectEqual(Rect.empty, codec.placeObjectFit(box, nan, 50, mode, .center));
        try t.expectEqual(Rect.empty, codec.placeObjectFit(box, 50, inf, mode, .center));
        try t.expectEqual(Rect.empty, codec.placeObjectFit(.{ .w = inf, .h = 100 }, 50, 50, mode, .center));
        try t.expectEqual(Rect.empty, codec.placeObjectFit(.{ .x = nan, .w = 9, .h = 9 }, 50, 50, mode, .center));

        try expectPlaced(box, 0, 50, mode, .center);
        try expectPlaced(box, 50, -1, mode, .center);
        const flat: Rect = .{ .x = 1, .y = 2, .w = 0, .h = 100 };
        try t.expectEqual(flat, codec.placeObjectFit(flat, 50, 50, mode, .center));
    }
    // A scale that overflows leaves nothing to draw.
    try t.expectEqual(Rect.empty, codec.placeObjectFit(box, 1e-45, 50, .cover, .center));
    // Contain takes the finite side of the same pair.
    const thin = codec.placeObjectFit(box, 1e-45, 50, .contain, .center);
    try t.expectEqual(100, thin.h);
}

test "object-fit of an image much smaller than a pixel" {
    // The scale is about 1e39, which no `f32` holds.
    const tiny: f32 = 1e-37;
    try expectPlaced(.{ .x = 60, .y = 20, .w = 100, .h = 100 }, tiny, tiny, .contain, .center);
    try expectPlaced(.{ .x = 10, .y = -30, .w = 200, .h = 200 }, tiny, tiny, .cover, .center);
    try expectPlaced(.{ .x = 110, .y = 70, .w = tiny, .h = tiny }, tiny, tiny, .scale_down, .center);
    try t.expectEqual(Rect{ .w = 100, .h = 100 }, codec.placeObjectFit(.{ .w = 100, .h = 100 }, tiny, tiny, .contain, .center));
}
