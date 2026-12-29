//! The interpreter by itself: arithmetic, rounding, and programs that never end.

const std = @import("std");
const bytecode = @import("bytecode.zig");
const state = @import("bytecode_state.zig");
const testing = std.testing;

const Result = struct { stack: []const i32, steps: usize, failed: bool };

const Bench = struct {
    stack: [64]i32 = undefined,
    functions: [8]bytecode.Definition = @splat(.{}),
    instructions: [4]bytecode.Definition = @splat(.{}),
    cvt: [4]i32 = .{ 100, -50, 0, 7 },
    storage: [4]i32 = @splat(0),
    points: [6]state.Point = @splat(.{}),
    original: [6]state.Point = @splat(.{}),
    unscaled: [6]state.Point = @splat(.{}),
    flags: [6]state.Flags = @splat(.{}),

    /// Runs code as a font's or a control value program, without a glyph, or as a glyph's.
    fn run(self: *Bench, stage: bytecode.Stage, code: []const u8) Result {
        var programs: [3][]const u8 = @splat(&.{});
        programs[@backingInt(stage)] = code;
        var machine: bytecode.Machine = .{
            .code = programs,
            .graphics = .{ .kept = .{ .scale = 1 << 16, .ppem = 12 }, .zones = .{ .{}, if (stage == .glyph) .{
                .unscaled = &self.unscaled,
                .original = &self.original,
                .points = &self.points,
                .flags = &self.flags,
                .contours = &.{1},
            } else .{} } },
            .memory = .{ .stack = &self.stack, .functions = &self.functions, .instructions = &self.instructions, .cvt = &self.cvt, .storage = &self.storage },
        };
        const failed = if (machine.run(stage)) false else |_| true;
        return .{ .stack = self.stack[0..machine.top], .steps = machine.steps, .failed = failed };
    }
};

/// Pushes a number as a word.
fn word(comptime v: i16) [3]u8 {
    const bits: u16 = @bitCast(v);
    return .{ 0xB8, bits >> 8, bits & 0xFF };
}

test "instructions compute with 26 bits before the point and 6 after it" {
    const cases = .{
        .{ &.{30}, word(10) ++ word(20) ++ .{0x60} },
        .{ &.{-10}, word(10) ++ word(20) ++ .{0x61} },
        .{ &.{96}, word(192) ++ word(128) ++ .{0x62} }, // 3 / 2
        .{ &.{-42}, word(-128) ++ word(192) ++ .{0x62} }, // -2 / 3, cut off
        .{ &.{384}, word(192) ++ word(128) ++ .{0x63} }, // 3 * 2
        .{ &.{ -1, 1 }, word(-32) ++ word(1) ++ .{0x63} ++ word(32) ++ word(1) ++ .{0x63} }, // halves away from zero
        .{ &.{ 5, -5 }, word(-5) ++ .{0x64} ++ word(5) ++ .{0x65} },
        .{ &.{ 64, -128 }, word(127) ++ .{0x66} ++ word(-65) ++ .{0x66} },
        .{ &.{ 128, -64 }, word(65) ++ .{0x67} ++ word(-127) ++ .{0x67} },
        .{ &.{ 9, -3 }, word(9) ++ word(-3) ++ .{0x8B} ++ word(9) ++ word(-3) ++ .{0x8C} },
        .{ &.{ 1, 0, 1, 1, 0, 0 }, word(1) ++ word(2) ++ .{0x50} ++ word(2) ++ word(1) ++ .{0x51} ++ word(2) ++ word(1) ++ .{0x52} ++
            word(2) ++ word(2) ++ .{0x53} ++ word(1) ++ word(2) ++ .{0x54} ++ word(2) ++ word(2) ++ .{0x55} },
        .{ &.{ 0, 1, 1 }, word(1) ++ word(0) ++ .{0x5A} ++ word(1) ++ word(0) ++ .{0x5B} ++ word(0) ++ .{0x5C} },
        .{ &.{ 1, 0, 0, 1 }, word(64) ++ .{0x56} ++ word(128) ++ .{0x56} ++ word(64) ++ .{0x57} ++ word(128) ++ .{0x57} },
        .{ &.{ 2, 1, 2 }, .{ 0xB1, 1, 2, 0x23, 0xB0, 2, 0x25 } ++ .{} }, // swap, then copy the second
        .{ &.{ 2, 3, 1 }, .{ 0xB3, 1, 2, 3, 3, 0x26 } ++ .{} }, // the third moves to the top
        .{ &.{ 2, 3, 1 }, .{ 0xB2, 1, 2, 3, 0x8A } ++ .{} },
        .{ &.{ 4, 4, 2 }, .{ 0xB0, 4, 0x20, 0x24 } ++ .{} },
        .{ &.{ 0, 100 }, .{ 0xB0, 9, 0x45, 0xB0, 0, 0x45 } ++ .{} }, // a value that is not there is 0
        .{ &.{ 12, 768 }, .{ 0x4B, 0x4C } ++ .{} },
        .{ &.{ 0x4000, 0, 0, 0x4000 }, .{ 0x01, 0x0C, 0x00, 0x0D } ++ .{} },
        .{ &.{40}, .{ 0xB0, 1, 0x88 } ++ .{} },
        // A branch that is not taken may hold others.
        .{ &.{ 5, 7 }, .{ 0xB0, 0, 0x58, 0xB0, 1, 0x58, 0xB0, 4, 0x1B, 0xB0, 9, 0x59, 0x1B, 0xB0, 5, 0x59, 0xB0, 7 } ++ .{} },
    };
    inline for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var bench: Bench = .{};
        const code: []const u8 = &c[1];
        const got = bench.run(.control_values, code);
        try testing.expectEqualSlices(i32, c[0], got.stack);
        try testing.expect(!got.failed);
    }
}

test "distances round as each state says" {
    const Mode = state.Rounding.Mode;
    const cases = [_]struct { Mode, []const [2]i32 }{
        .{ .grid, &.{ .{ 0, 0 }, .{ 31, 0 }, .{ 32, 64 }, .{ 95, 64 }, .{ 96, 128 }, .{ -31, 0 }, .{ -32, -64 } } },
        .{ .half_grid, &.{ .{ 0, 32 }, .{ 63, 32 }, .{ 64, 96 }, .{ -1, -32 }, .{ -64, -96 } } },
        .{ .double_grid, &.{ .{ 15, 0 }, .{ 16, 32 }, .{ 47, 32 }, .{ 48, 64 }, .{ -16, -32 } } },
        .{ .down, &.{ .{ 63, 0 }, .{ 64, 64 }, .{ -63, 0 }, .{ -65, -64 } } },
        .{ .up, &.{ .{ 0, 0 }, .{ 1, 64 }, .{ 64, 64 }, .{ 65, 128 }, .{ -1, -64 } } },
        .{ .off, &.{ .{ 17, 17 }, .{ -17, -17 } } },
    };
    for (cases) |c| for (c[1]) |pair| {
        errdefer std.debug.print("{t}: {d}\n", .{ c[0], pair[0] });
        try testing.expectEqual(pair[1], (state.Rounding{ .mode = c[0] }).apply(pair[0]));
    };
    // The other states, spelled out by period, phase and threshold.
    for ([_]struct { Mode, i32 }{ .{ .grid, 0x48 }, .{ .half_grid, 0x68 }, .{ .double_grid, 0x08 }, .{ .down, 0x44 }, .{ .up, 0x40 } }) |c| {
        var super: state.Rounding = .{};
        super.choose(.super, 0x4000, c[1]);
        for (0..600) |i| {
            const distance = @as(i32, @intCast(i)) - 300;
            errdefer std.debug.print("{t}: {d}\n", .{ c[0], distance });
            try testing.expectEqual((state.Rounding{ .mode = c[0] }).apply(distance), super.apply(distance));
        }
    }
    // Along a diagonal the period is half of the square root of 2.
    var diagonal: state.Rounding = .{};
    diagonal.choose(.super_45, 0x2D41, 0x08);
    try testing.expectEqual([3]i32{ 0, 22, 44 }, [3]i32{ diagonal.apply(8), diagonal.apply(22), diagonal.apply(40) });
}

test "directions have the length one" {
    for ([_][2]i32{ .{ 3, 4 }, .{ -3, 4 }, .{ 1, 1 }, .{ 32767, -1 }, .{ -5, -12 }, .{ 1 << 30, 1 << 30 }, .{ 7, 0 }, .{ 0, -7 } }) |v| {
        const got = state.normalize(v[0], v[1]);
        const x: f64 = @floatFromInt(v[0]);
        const y: f64 = @floatFromInt(v[1]);
        const length = @sqrt(x * x + y * y);
        errdefer std.debug.print("{any}: {any}\n", .{ v, got });
        try testing.expectApproxEqAbs(x / length * 0x4000, @as(f64, @floatFromInt(got.x)), 1.5);
        try testing.expectApproxEqAbs(y / length * 0x4000, @as(f64, @floatFromInt(got.y)), 1.5);
    }
}

test "programs that never end are stopped" {
    const cases = [_]struct { stage: bytecode.Stage, code: []const u8 }{
        // To itself, and backwards.
        .{ .stage = .font, .code = &.{ 0xB0, 0, 0x1C } },
        .{ .stage = .font, .code = &.{ 0xB8, 0xFF, 0xFD, 0x1C } },
        .{ .stage = .glyph, .code = &.{ 0xB8, 0xFF, 0xFD, 0x1C } },
        // A function that calls itself, and one that is called 32767 times, which does it again.
        .{ .stage = .font, .code = &.{ 0xB0, 0, 0x2C, 0xB0, 0, 0x2B, 0x2D, 0xB0, 0, 0x2B } },
        .{ .stage = .font, .code = &.{ 0xB0, 0, 0x2C, 0xB9, 0x7F, 0xFF, 0, 0, 0x2A, 0x2D, 0xB9, 0x7F, 0xFF, 0, 0, 0x2A } },
        // An instruction defined by itself.
        .{ .stage = .font, .code = &.{ 0xB0, 0x28, 0x89, 0x28, 0x2D, 0x28 } },
        // Definitions and branches without an end, and a function that is not there.
        .{ .stage = .font, .code = &.{ 0xB0, 0, 0x2C, 0x18 } },
        .{ .stage = .font, .code = &.{ 0xB0, 0, 0x58, 0x18 } },
        .{ .stage = .font, .code = &.{ 0xB8, 0x80, 0, 0x2B } },
        // A stack that overflows, and a push that is cut off.
        .{ .stage = .font, .code = &@as([65]u8, @splat(0x24)) },
        .{ .stage = .font, .code = &.{ 0x40, 200, 1, 2, 3 } },
        // Before the start of the code.
        .{ .stage = .font, .code = &.{ 0xB8, 0x80, 0, 0x1C } },
    };
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var bench: Bench = .{};
        const got = bench.run(c.stage, c.code);
        try testing.expect(got.failed);
        try testing.expect(got.steps < 200_000);
    }
}

test "every instruction takes any numbers" {
    // As numbers of points, values, functions and zones these are right, or just or far too large.
    const numbers = [_]i16{ 0, 1, 2, 3, 5, 6, -1, 64, 32767, -32768 };
    for (0..256) |op| for (numbers) |a| for (numbers) |b| {
        var code: [40]u8 = undefined;
        // Each program puts the points into another zone, and turns the vectors.
        code[0..7].* = .{ @intCast(op % 14), 0xB0, @intCast((@as(usize, @intCast(a & 1)) + op) & 1), 0x16, 0xB0, @intCast(op & 3), 0x10 };
        code[7] = 0xBF;
        for (0..8) |i| std.mem.writeInt(i16, code[8 + i * 2 ..][0..2], if (i % 2 == 0) a else b, .big);
        @memset(code[24..], 0x18);
        code[24] = @intCast(op);
        code[32] = @intCast(op);
        inline for (.{ .font, .control_values, .glyph }) |stage| {
            var bench: Bench = .{};
            for (&bench.points, &bench.original, &bench.unscaled, 0..) |*p, *o, *u, i| {
                p.* = .{ .x = @as(i32, @intCast(i)) * 100, .y = if (i % 2 == 0) std.math.maxInt(i32) else -70 };
                o.* = p.*;
                u.* = .{ .x = p.x, .y = std.math.minInt(i32) };
            }
            const got = bench.run(stage, &code);
            try testing.expect(got.steps <= 1_100_000);
        }
    };
}

test "searches and pairs are counted as steps" {
    const cases = [_]struct { usize, []const u8 }{
        // Two pairs of nothing, for control values and then without a size that fits.
        .{ 4, &.{ 0xB4, 0, 0, 0, 0, 2, 0x73 } },
        .{ 2, &.{ 0xB4, 0, 0, 0, 0, 2, 0x74 } },
        // A function with the number of its place is there at once; for another all 8 are searched.
        .{ 14, &.{ 0xB0, 2, 0x2C, 0x2D, 0xB0, 2, 0x2B } },
        .{ 22, &.{ 0xB0, 100, 0x2C, 0x2D, 0xB0, 100, 0x2B } },
        // Defining and running an instruction searches 4.
        .{ 13, &.{ 0xB0, 0x28, 0x89, 0x2D, 0x28 } },
        // One more for every 16 numbers that a push copies, bytes or words.
        .{ 1, &(.{ 0x40, 15 } ++ @as([15]u8, @splat(1))) },
        .{ 2, &(.{ 0x40, 16 } ++ @as([16]u8, @splat(1))) },
        .{ 4, &(.{ 0x41, 48 } ++ @as([96]u8, @splat(1))) },
    };
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var bench: Bench = .{};
        const got = bench.run(.font, c[1]);
        try testing.expect(!got.failed);
        try testing.expectEqual(c[0], got.steps);
    }
}
