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
    /// There are fewer than six samples of one of them, so nobody knows how uncertain it is.
    unknown,

    pub fn of(target: stats.Summary, baseline: stats.Summary) Rank {
        const a = target.interval orelse return .unknown;
        const b = baseline.interval orelse return .unknown;
        if (isNoisy(target.median, a) or isNoisy(baseline.median, b)) return .noisy;
        return if (a.low <= b.high and b.low <= a.high) .undecided else .ranked;
    }
};

/// Whether the interval goes too far to either side of the median.
pub fn isNoisy(median: f64, interval: stats.Summary.Interval) bool {
    return @max(median - interval.low, interval.high - median) > max_uncertainty * median;
}

/// What the machine did besides, while one operation was timed. One reading for each round.
pub const Activity = struct {
    op: []const u8,
    labels: []const u8,
    /// The load average over one minute, which includes the benchmark. Null if nobody could read it.
    load: ?stats.Summary,
    /// Zig compilers and test builds, of which the benchmark runs none by then.
    compilers: ?stats.Summary,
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

/// The interval of six samples goes from the first to the last.
fn from(low: f64, middle: f64, high: f64) stats.Summary {
    var samples = [_]f64{ low, middle, middle, middle, middle, high };
    return stats.Summary.of(&samples).?;
}

test "a median that may be off by more than a tenth to one side gets no rank" {
    const steady = from(95, 100, 105);
    try testing.expectEqual(.ranked, Rank.of(from(145, 150, 155), steady));
    try testing.expectEqual(.ranked, Rank.of(from(135, 150, 165), steady));
    try testing.expectEqual(.noisy, Rank.of(from(149, 150, 166), steady));
    try testing.expectEqual(.noisy, Rank.of(from(134, 150, 151), steady));
    try testing.expectEqual(.noisy, Rank.of(steady, from(149, 150, 166)));
}

test "too few samples get no rank, however far apart they are" {
    var one = [_]f64{100};
    try testing.expectEqual(.unknown, Rank.of(from(1, 1, 1), stats.Summary.of(&one).?));
    try testing.expectEqual(.unknown, Rank.of(stats.Summary.of(&one).?, from(1, 1, 1)));
}

test "intervals that touch leave it undecided" {
    const steady = from(95, 100, 105);
    try testing.expectEqual(.undecided, Rank.of(from(105, 110, 115), steady));
    try testing.expectEqual(.undecided, Rank.of(steady, from(105, 110, 115)));
    try testing.expectEqual(.ranked, Rank.of(from(106, 111, 116), steady));
}

test "only Zig at work is a compiler" {
    try testing.expect(isCompiler("/opt/zig-0.17.1/zig\x00test\x00-Osafe\x00"));
    try testing.expect(isCompiler("zig\x00build-exe\x00"));
    for ([_][]const u8{ "", "zig", "zig\x00build\x00test\x00", "/bin/sh\x00zig\x00test\x00", "ziggy\x00test\x00" }) |command| try testing.expect(!isCompiler(command));
}
