//! Summaries of samples.

const std = @import("std");

pub const Summary = struct {
    count: usize,
    median: f64,
    /// Quarter and three quarters of the way through the sorted samples.
    p25: f64,
    p75: f64,
    /// Where the true median is with 95% confidence, whatever the distribution. Null for fewer
    /// than six samples, which cannot say that.
    interval: ?Interval,
    min: f64,
    max: f64,
    mean: f64,
    /// Of a sample, so divided by one less than the count.
    deviation: f64,

    pub const Interval = struct { low: f64, high: f64 };

    /// Null without samples. Sorts them.
    pub fn of(samples: []f64) ?Summary {
        if (samples.len == 0) return null;
        std.mem.sort(f64, samples, {}, std.sort.asc(f64));
        const count: f64 = @floatFromInt(samples.len);
        var sum: f64 = 0;
        for (samples) |x| sum += x;
        const mean = sum / count;
        const outside = samplesOutside(samples.len);
        var squares: f64 = 0;
        for (samples) |x| squares += (x - mean) * (x - mean);
        return .{
            .count = samples.len,
            .median = quantile(samples, 0.5),
            .p25 = quantile(samples, 0.25),
            .p75 = quantile(samples, 0.75),
            .interval = if (outside) |n| .{ .low = samples[n], .high = samples[samples.len - 1 - n] } else null,
            .min = samples[0],
            .max = samples[samples.len - 1],
            .mean = mean,
            .deviation = if (samples.len > 1) @sqrt(squares / (count - 1)) else 0,
        };
    }
};

/// How many of the sorted samples to leave out at either end. The number of samples below the
/// median follows a binomial distribution, so this is as many as have a chance of 2.5% at most.
/// Null if even the smallest and the largest sample are too close together for that.
fn samplesOutside(count: usize) ?usize {
    const n: f64 = @floatFromInt(count);
    var sum: f64 = 0;
    for (0..count / 2 + 1) |below| {
        const k: f64 = @floatFromInt(below);
        // As logarithms, because half to the power of a thousand is zero.
        const ways = std.math.lgamma(f64, n + 1) - std.math.lgamma(f64, k + 1) - std.math.lgamma(f64, n - k + 1);
        sum += @exp(ways - n * @log(2.0));
        if (sum > 0.025) return if (below == 0) null else below - 1;
    }
    unreachable; // The lower half of the distribution is at least a half.
}

/// Between the two samples next to it, when it falls between them.
fn quantile(sorted: []const f64, q: f64) f64 {
    const place = q * @as(f64, @floatFromInt(sorted.len - 1));
    const below: usize = @intFromFloat(@floor(place));
    const above = @min(below + 1, sorted.len - 1);
    return sorted[below] + (sorted[above] - sorted[below]) * (place - @floor(place));
}

/// Null unless there is a value for everything. A mean over the operations that happen to be
/// there would flatter whoever failed the slow ones.
pub fn geometricMean(values: []const ?f64) ?f64 {
    if (values.len == 0) return null;
    var sum: f64 = 0;
    for (values) |value| {
        const x = value orelse return null;
        if (!(x > 0)) return null;
        sum += @log(x);
    }
    return @exp(sum / @as(f64, @floatFromInt(values.len)));
}

const testing = std.testing;

test "medians of odd and even counts" {
    var odd = [_]f64{ 9, 1, 5 };
    try testing.expectEqual(5, Summary.of(&odd).?.median);
    var even = [_]f64{ 8, 1, 4, 2 };
    try testing.expectEqual(3, Summary.of(&even).?.median);
    var one = [_]f64{7};
    const single = Summary.of(&one).?;
    try testing.expectEqual(7, single.median);
    try testing.expectEqual(0, single.deviation);
    try testing.expect(Summary.of(&.{}) == null);
}

test "spread" {
    var samples = [_]f64{ 5, 3, 1, 2, 4 };
    const s = Summary.of(&samples).?;
    try testing.expectEqual(2, s.p25);
    try testing.expectEqual(4, s.p75);
    try testing.expectEqual(1, s.min);
    try testing.expectEqual(5, s.max);
    try testing.expectEqual(3, s.mean);
    try testing.expectApproxEqAbs(@sqrt(2.5), s.deviation, 1e-12);
}

test "the interval of the median is that of the sign test" {
    // The rank of the lower end, from tables. The last one is where half to that power is zero.
    for ([_][2]usize{ .{ 6, 1 }, .{ 10, 2 }, .{ 15, 4 }, .{ 28, 9 }, .{ 100, 40 }, .{ 1100, 518 } }) |pair| {
        var samples: [1100]f64 = undefined;
        for (samples[0..pair[0]], 1..) |*sample, rank| sample.* = @floatFromInt(rank);
        const interval = Summary.of(samples[0..pair[0]]).?.interval.?;
        try testing.expectEqual(@as(f64, @floatFromInt(pair[1])), interval.low);
        try testing.expectEqual(@as(f64, @floatFromInt(pair[0] + 1 - pair[1])), interval.high);
    }
    var few = [_]f64{ 1, 2, 3, 4, 5 };
    for (1..6) |count| try testing.expect(Summary.of(few[0..count]).?.interval == null);
}

test "a geometric mean needs every value" {
    try testing.expectApproxEqAbs(2, geometricMean(&.{ 1, 2, 4 }).?, 1e-12);
    try testing.expectApproxEqAbs(1, geometricMean(&.{ 0.5, 2 }).?, 1e-12);
    try testing.expect(geometricMean(&.{ 1, null, 4 }) == null);
    try testing.expect(geometricMean(&.{ 1, 0 }) == null);
    try testing.expect(geometricMean(&.{}) == null);
}
