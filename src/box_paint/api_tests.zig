//! The module as others see it: what is public, and that any argument is safe. The hostile
//! arguments count in Debug and ReleaseSafe, where what is undefined otherwise stops the test.

const std = @import("std");
const bp = @import("root.zig");

const testing = std.testing;
const nan = std.math.nan(f32);
const inf = std.math.inf(f32);
const huge = std.math.floatMax(f32);
const wild = [_]f32{ nan, inf, -inf, huge, -huge, 1e30, -1e30, 3e9, 1e6, -1e6, 999_900.5, 70000, 8001, 4000, -5000, -1, 0, 1e-40, 0.4, 1, 3.5, 20 };

test "only the canvas, painting, values and parsers are public" {
    const expected = [_][]const u8{
        "Canvas",           "Error",             "max_mask_pixels", "Rect",            "Color",               "BorderWidths",
        "IntClip",          "CornerRadiiSpec",   "CornerSpec",      "RadiusDim",       "ResolvedCornerRadii", "BoxShadow",
        "max_shadows",      "Gradient",          "LinearGradient",  "LinearDirection", "RadialGradient",      "RadialShape",
        "RadialSize",       "RadialPosition",    "ColorStop",       "StopPosition",    "StopsError",          "max_stops",
        "LengthContext",    "parseBorderRadius", "parseBoxShadow",  "parseGradient",   "parseColor",          "Options",
        "Box",              "paintBox",          "fillBox",         "fillGradient",    "strokeBorder",        "paintOuterShadow",
        "paintInsetShadow",
    };
    const names = @typeInfo(bp).@"struct".decl_names;
    for (names) |name| for (expected) |e| {
        if (std.mem.eql(u8, name, e)) break;
    } else {
        std.debug.print("{s}\n", .{name});
        return error.NotForOthers;
    };
    try testing.expectEqual(expected.len, names.len);
}

const Wild = struct {
    r: std.Random,

    fn number(self: Wild, usual: f32) f32 {
        return if (self.r.uintLessThan(u8, 3) == 0) wild[self.r.uintLessThan(usize, wild.len)] else usual;
    }

    fn whole(self: Wild) i32 {
        const some = [_]i32{ std.math.minInt(i32), std.math.maxInt(i32), -1, 0, 3, 17, 40, 1_000_000 };
        return some[self.r.uintLessThan(usize, some.len)];
    }

    fn rect(self: Wild) bp.Rect {
        return .{ .x = self.number(3), .y = self.number(-4), .w = self.number(30), .h = self.number(25) };
    }

    fn color(self: Wild) bp.Color {
        return .{ .r = self.r.int(u8), .g = self.r.int(u8), .b = self.r.int(u8), .a = if (self.r.boolean()) 255 else self.r.int(u8) };
    }

    /// As a caller may fill it in, without any of the functions that would limit it.
    fn radii(self: Wild) bp.ResolvedCornerRadii {
        var out: bp.ResolvedCornerRadii = .{};
        inline for (@typeInfo(bp.ResolvedCornerRadii).@"struct".field_names) |name| @field(out, name) = self.number(6);
        return out;
    }

    fn widths(self: Wild) bp.BorderWidths {
        return .{ .top = self.number(1), .right = self.number(2), .bottom = self.number(1), .left = self.number(1) };
    }

    fn shadow(self: Wild) bp.BoxShadow {
        return .{
            .offset_x = self.number(2),
            .offset_y = self.number(-3),
            .blur_radius = self.number(4),
            .spread_radius = self.number(1),
            .color = self.color(),
            .inset = self.r.boolean(),
        };
    }

    fn position(self: Wild) bp.StopPosition {
        return switch (self.r.uintLessThan(u8, 3)) {
            0 => .auto,
            1 => .{ .px = self.number(5) },
            else => .{ .percent = self.number(40) },
        };
    }

    fn gradient(self: Wild) bp.Gradient {
        // Counts that nobody has set stops for.
        const counts = [_]u8{ 0, 1, 2, 3, 63, 64, 65, 255 };
        const count = counts[self.r.uintLessThan(usize, counts.len)];
        const known = self.r.uintLessThan(usize, 5);
        if (self.r.boolean()) {
            var g: bp.LinearGradient = .{ .repeating = self.r.boolean(), .stop_count = count };
            g.direction = if (self.r.boolean()) .{ .angle_rad = self.number(1) } else .{ .to_corner = .bottom_left };
            for (g.stops[0..known]) |*s| s.* = .{ .color = self.color(), .pos = self.position() };
            return .{ .linear = g };
        }
        var g: bp.RadialGradient = .{ .repeating = self.r.boolean(), .stop_count = count };
        g.shape = if (self.r.boolean()) .circle else .ellipse;
        g.size = switch (self.r.uintLessThan(u8, 3)) {
            0 => .{ .extent = .closest_corner },
            1 => .{ .explicit_circle = self.position() },
            else => .{ .explicit_ellipse = .{ .rx = self.position(), .ry = self.position() } },
        };
        g.pos_x = .{ .px = self.number(9) };
        g.pos_y = .{ .percent = self.number(50) };
        for (g.stops[0..known]) |*s| s.* = .{ .color = self.color(), .pos = self.position() };
        return .{ .radial = g };
    }
};

test "painting takes any argument" {
    var prng: std.Random.DefaultPrng = .init(23);
    const w: Wild = .{ .r = prng.random() };
    const guard = 64;
    var memory: [guard + 40 * 30 * 4 + guard]u8 = @splat(0x5a);
    for (0..6000) |i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var canvas: bp.Canvas = try .init(memory[guard..][0 .. 40 * 30 * 4], 40, 30);
        if (w.r.boolean()) canvas.clip = .{ .x0 = w.whole(), .y0 = w.whole(), .x1 = w.whole(), .y1 = w.whole() };
        if (w.r.boolean()) canvas.alpha = .premultiplied;
        const options: bp.Options = .{ .opacity = w.number(1), .snap = w.r.boolean() };
        const g = w.gradient();
        const shadows = [_]bp.BoxShadow{ w.shadow(), w.shadow() };
        const gpa = testing.allocator;
        try allowed(switch (i % 6) {
            0 => bp.paintBox(gpa, &canvas, .{
                .rect = w.rect(),
                .radii = w.radii(),
                .background = w.color(),
                .gradient = &g,
                .border = w.widths(),
                .border_color = w.color(),
                .shadows = &shadows,
            }, options),
            1 => bp.fillBox(&canvas, w.rect(), w.radii(), w.color(), options),
            2 => bp.fillGradient(&canvas, w.rect(), w.radii(), &g, options),
            3 => bp.strokeBorder(gpa, &canvas, w.rect(), w.radii(), w.widths(), w.color(), options),
            4 => bp.paintOuterShadow(gpa, &canvas, w.rect(), w.radii(), shadows[0], w.r.boolean(), options),
            else => bp.paintInsetShadow(gpa, &canvas, w.rect(), w.radii(), w.widths(), shadows[0], options),
        });
        for (memory[0..guard] ++ memory[memory.len - guard ..]) |v| try testing.expectEqual(0x5a, v);
    }
}

fn allowed(result: bp.Error!void) !void {
    result catch |err| if (err != error.MaskTooLarge) return err;
}

test "a canvas that was put together by hand paints only what it has" {
    var memory: [40 * 30 * 4]u8 = @splat(255);
    const gpa = testing.allocator;
    const most = std.math.maxInt(u32);
    const Size = struct { usize, u32, u32, u32 };
    for ([_]Size{
        .{ 0, 40, 30, 40 },            .{ 3, 40, 30, 40 },              .{ memory.len, 40, 300, 40 }, .{ memory.len, 41, 30, 41 },
        .{ memory.len, 40, 30, most }, .{ memory.len, most, 30, 0 },    .{ memory.len, 40, most, 0 }, .{ memory.len, 0, 0, 0 },
        .{ 40 * 4, most, most, most }, .{ memory.len - 1, 40, 30, 40 },
    }) |s| {
        errdefer std.debug.print("{any}\n", .{s});
        const canvas: bp.Canvas = .{ .pixels = memory[0..s[0]], .width = s[1], .height = s[2], .stride = s[3] };
        for ([_]f32{ 0, 7 }) |radius| for ([_]bp.Rect{ .{ .x = 2, .y = 3, .w = 34, .h = 25 }, .{ .x = -20, .y = -20, .w = 300, .h = 400 } }) |r| {
            try bp.paintBox(gpa, &canvas, .{
                .rect = r,
                .radii = .uniform(radius, r.w, r.h),
                .background = .black,
                .border = .uniform(1),
                .shadows = &.{ .{ .blur_radius = 5 }, .{ .blur_radius = 3, .inset = true } },
            }, .{});
        };
    }
    // Stops of a gradient that nobody has set are transparent.
    @memset(&memory, 255);
    const canvas: bp.Canvas = try .init(&memory, 40, 30);
    bp.fillGradient(&canvas, .{ .w = 40, .h = 30 }, .{}, &.{ .linear = .{ .stop_count = 9 } }, .{});
    bp.fillGradient(&canvas, .{ .w = 40, .h = 30 }, .{}, &.{ .radial = .{ .stop_count = 9 } }, .{});
    for (memory) |v| try testing.expectEqual(255, v);
}

test "values that were put together by hand mean what they would otherwise" {
    var memory: [2][60 * 50 * 4]u8 = undefined;
    const gpa = testing.allocator;
    const rect: bp.Rect = .{ .x = 5, .y = 5, .w = 50, .h = 40 };
    const round: bp.ResolvedCornerRadii = .uniform(20, 50, 40);
    // Radii that nobody has scaled down.
    var radii: bp.ResolvedCornerRadii = .{};
    inline for (@typeInfo(bp.ResolvedCornerRadii).@"struct".field_names) |name| @field(radii, name) = 9999;
    for (0..5) |kind| {
        for (&memory, [_]bp.ResolvedCornerRadii{ round, radii }) |*pixels, r| {
            @memset(pixels, 255);
            const canvas: bp.Canvas = try .init(pixels, 60, 50);
            switch (kind) {
                0 => bp.fillBox(&canvas, rect, r, .black, .{}),
                1 => try bp.strokeBorder(gpa, &canvas, rect, r, .uniform(3), .black, .{}),
                2 => try bp.paintOuterShadow(gpa, &canvas, rect, r, .{ .blur_radius = 6 }, false, .{}),
                3 => try bp.paintInsetShadow(gpa, &canvas, rect, r, .{}, .{ .blur_radius = 6 }, .{}),
                else => try bp.paintBox(gpa, &canvas, .{ .rect = rect, .radii = r, .background = .black, .border = .uniform(2), .border_color = .rgb(0xff0000) }, .{}),
            }
        }
        errdefer std.debug.print("kind {d}\n", .{kind});
        try testing.expectEqualSlices(u8, &memory[0], &memory[1]);
    }
    // Shadows with a number that is none, or a blur below zero, are not there.
    @memset(&memory[0], 255);
    const canvas: bp.Canvas = try .init(&memory[0], 60, 50);
    for ([_]bp.BoxShadow{ .{ .blur_radius = nan }, .{ .blur_radius = -1 }, .{ .blur_radius = inf }, .{ .offset_x = nan }, .{ .offset_y = -inf }, .{ .spread_radius = nan } }) |s| {
        try bp.paintOuterShadow(gpa, &canvas, rect, round, s, false, .{});
        try bp.paintInsetShadow(gpa, &canvas, rect, round, .{}, s, .{});
    }
    for (memory[0]) |v| try testing.expectEqual(255, v);
    // Stops that nobody has set are known: while compiling, `undefined` cannot be compared.
    comptime for (0..bp.max_stops) |i| {
        for ([_]bp.ColorStop{ (bp.LinearGradient{}).stops[i], (bp.RadialGradient{}).stops[i] }) |s| {
            if (s.color.a != 0 or s.pos != .auto) unreachable;
        }
    };
}

test "the methods of the values take any number" {
    var prng: std.Random.DefaultPrng = .init(5);
    const w: Wild = .{ .r = prng.random() };
    for (0..20_000) |_| {
        const a = w.number(5);
        const b = w.number(7);
        const c = w.number(2);
        const r = w.rect();
        _ = .{ r.isEmpty(), r.isFinite(), r.isWhole(), r.snapped(), r.grown(a), r.inset(w.widths()) };
        _ = .{ w.widths().snapped(), w.widths().within(r), w.widths().isWhole(), w.widths().isZero() };
        const area: bp.IntClip = .{ .x0 = w.whole(), .y0 = w.whole(), .x1 = w.whole(), .y1 = w.whole() };
        for ([_]bp.IntClip{ area, .fromRect(r), .rounded(r) }) |clip| {
            const other = clip.expand(w.r.int(u31)).intersect(area);
            _ = .{ other.width(), other.height(), other.isEmpty(), other.maskSize() };
        }
        var radii = w.radii();
        _ = .{ radii.insetBy(a, b, c), radii.insetEdges(a, b, c, a, b, c), radii.outsetFor(a, b, c), radii.adjustForSpread(a, b, c), radii.isZero(), radii.isFinite() };
        radii.clampToBox(a, b);
        try testing.expect(radii.isFinite());
        const spec: bp.CornerRadiiSpec = .{ .tl = .{ .x = .{ .value = a, .is_percent = true }, .y = .{ .value = b } }, .br = .{ .x = .{ .value = c }, .y = .{ .value = a } } };
        try testing.expect(spec.resolve(b, c).isFinite() and bp.CornerRadiiSpec.uniformPx(a).resolve(b, c).isFinite() and bp.ResolvedCornerRadii.uniform(a, b, c).isFinite());
        var resolved = [_]f32{0};
        switch (w.gradient()) {
            .linear => |g| {
                resolved[0] = g.direction.resolveAxis(a, b).length;
                var out: @typeInfo(@typeInfo(@TypeOf(bp.LinearGradient.resolveStops)).@"fn".param_types[2].?).pointer.child = undefined;
                for (out[0..g.resolveStops(c, &out)]) |s| try testing.expect(std.math.isFinite(s.t));
            },
            .radial => |g| {
                const size = g.resolveGeometry(a, b);
                try testing.expect(std.math.isFinite(size.rx) and std.math.isFinite(size.cy));
            },
        }
        var shadows: [bp.max_shadows]bp.BoxShadow = undefined;
        const ctx: bp.LengthContext = .{ .em_px = a, .rem_px = b, .viewport_width = c, .viewport_height = a };
        for (shadows[0..bp.parseBoxShadow("1em 2rem 3vw 4vh red", .black, ctx, &shadows)]) |s| try testing.expect(s.isValid());
        _ = bp.parseBorderRadius("1em 2rem / 3vw 4%", ctx).resolve(a, b);
        _ = bp.parseGradient("radial-gradient(1em 2vw at 3vh 4rem, red 5em, blue)", .black, ctx);
    }
}
