//! Everything of the benchmark that needs no browser. `zig build test` runs its tests.

pub const canvas = @import("canvas.zig");
pub const gates = @import("gates.zig");
pub const labels = @import("labels.zig");
pub const model = @import("model.zig");
pub const noise = @import("noise.zig");
pub const page = @import("page.zig");
pub const plan = @import("plan.zig");
pub const scorecard = @import("scorecard.zig");
pub const stats = @import("stats.zig");
pub const targets = @import("targets.zig");
pub const trace = @import("trace.zig");
pub const words = @import("words.zig");

test {
    _ = canvas;
    _ = gates;
    _ = labels;
    _ = model;
    _ = noise;
    _ = page;
    _ = plan;
    _ = scorecard;
    _ = stats;
    _ = targets;
    _ = trace;
    _ = words;
}
