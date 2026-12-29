//! What can be said on a machine that others use as well.

const std = @import("std");
const stats = @import("stats.zig");

/// How far the median may be off, as a part of it, before a cell gets no ratio.
pub const max_uncertainty = 0.1;

pub const Rank = enum {
    /// The intervals of the target and of the baseline do not touch.
    ranked,
    /// They do, so either may be the faster one.
    undecided,
    /// One of the two medians is too uncertain for a ratio.
    noisy,

    pub fn of(target: stats.Summary, baseline: stats.Summary) Rank {
        if (isNoisy(target) or isNoisy(baseline)) return .noisy;
        return if (target.low <= baseline.high and baseline.low <= target.high) .undecided else .ranked;
    }
};

pub fn isNoisy(summary: stats.Summary) bool {
    return (summary.high - summary.low) / 2 > max_uncertainty * summary.median;
}

/// What the machine did besides, while one operation was timed. One reading for each round.
pub const Activity = struct {
    op: []const u8,
    labels: []const u8,
    /// The load average over one minute, which includes the benchmark.
    load: stats.Summary,
    /// Zig compilers and test builds, of which the benchmark runs none by then.
    compilers: stats.Summary,
};

/// Whether a command line, as in /proc with a zero byte after each argument, is a Zig compiler at
/// work. `zig build` only waits for others.
pub fn isCompiler(command: []const u8) bool {
    var args = std.mem.splitScalar(u8, command, 0);
    if (!std.mem.eql(u8, std.fs.path.basenamePosix(args.first()), "zig")) return false;
    const verb = args.next() orelse return false;
    for ([_][]const u8{ "test", "run", "build-exe", "build-lib", "build-obj" }) |one| if (std.mem.eql(u8, verb, one)) return true;
    return false;
}

const testing = std.testing;

fn around(middle: f64, off: f64) stats.Summary {
    // The interval of six samples goes from the first to the last.
    var samples = [_]f64{ middle - off, middle, middle, middle, middle, middle + off };
    return stats.Summary.of(&samples).?;
}

test "a median that may be off by more than a tenth gets no rank" {
    try testing.expect(!isNoisy(around(100, 10)));
    try testing.expect(isNoisy(around(100, 11)));
    try testing.expectEqual(.ranked, Rank.of(around(150, 5), around(100, 5)));
    try testing.expectEqual(.noisy, Rank.of(around(150, 20), around(100, 5)));
    try testing.expectEqual(.noisy, Rank.of(around(150, 5), around(100, 20)));
}

test "intervals that touch leave it undecided" {
    try testing.expectEqual(.undecided, Rank.of(around(110, 5), around(100, 5)));
    try testing.expectEqual(.undecided, Rank.of(around(100, 5), around(110, 5)));
    try testing.expectEqual(.ranked, Rank.of(around(111, 5), around(100, 5)));
}

test "only Zig at work is a compiler" {
    try testing.expect(isCompiler("/opt/zig-0.17.1/zig\x00test\x00-Osafe\x00"));
    try testing.expect(isCompiler("zig\x00build-exe\x00"));
    for ([_][]const u8{ "", "zig", "zig\x00build\x00test\x00", "/bin/sh\x00zig\x00test\x00", "ziggy\x00test\x00" }) |command| try testing.expect(!isCompiler(command));
}
