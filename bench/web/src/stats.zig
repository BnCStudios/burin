//! Summaries of samples.

const std = @import("std");

pub const Summary = struct {
    count: usize,
    median: f64,
    /// Quarter and three quarters of the way through the sorted samples.
    p25: f64,
    p75: f64,
    min: f64,
    max: f64,
    mean: f64,
    /// Of a sample, so divided by one less than the count.
    deviation: f64,

    /// Null without samples. Sorts them.
    pub fn of(samples: []f64) ?Summary {
        if (samples.len == 0) return null;
        std.mem.sort(f64, samples, {}, std.sort.asc(f64));
        const count: f64 = @floatFromInt(samples.len);
        var sum: f64 = 0;
        for (samples) |x| sum += x;
        const mean = sum / count;
        var squares: f64 = 0;
        for (samples) |x| squares += (x - mean) * (x - mean);
        return .{
            .count = samples.len,
            .median = quantile(samples, 0.5),
            .p25 = quantile(samples, 0.25),
            .p75 = quantile(samples, 0.75),
            .min = samples[0],
            .max = samples[samples.len - 1],
            .mean = mean,
            .deviation = if (samples.len > 1) @sqrt(squares / (count - 1)) else 0,
        };
    }
};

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

test "a geometric mean needs every value" {
    try testing.expectApproxEqAbs(2, geometricMean(&.{ 1, 2, 4 }).?, 1e-12);
    try testing.expectApproxEqAbs(1, geometricMean(&.{ 0.5, 2 }).?, 1e-12);
    try testing.expect(geometricMean(&.{ 1, null, 4 }) == null);
    try testing.expect(geometricMean(&.{ 1, 0 }) == null);
    try testing.expect(geometricMean(&.{}) == null);
}
