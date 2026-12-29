//! What has to hold before a number counts.

const std = @import("std");
const stats = @import("stats.zig");
const trace = @import("trace.zig");

/// The only browser that results may come from. `build.zig.zon` pins its archive.
pub const browser_version = "158.0.8127.107";
pub const milestone = 158;

/// `product` is what `Browser.getVersion` says, such as "Chrome/158.0.8127.107".
pub fn isPinnedBrowser(product: []const u8) bool {
    const slash = std.mem.findScalar(u8, product, '/') orelse return false;
    const version = product[slash + 1 ..];
    const dot = std.mem.findScalar(u8, version, '.') orelse return false;
    const major = std.fmt.parseInt(u32, version[0..dot], 10) catch return false;
    return major == milestone and std.mem.eql(u8, version, browser_version);
}

/// Memory of a page after a collection of garbage, in bytes.
pub const Memory = struct {
    /// JavaScript objects and those of the DOM (`Runtime.getHeapUsage`).
    heap: f64,
    /// The DOM's part of `heap`.
    dom: f64 = 0,
    /// DOM nodes that are alive, in the page or not (`Memory.getDOMCounters`).
    nodes: f64 = 0,
    /// The linear memory of all WebAssembly instances. 0 without any.
    wasm: f64,
    /// What `performance.measureUserAgentSpecificMemory` says, which upstream reports.
    total: ?f64 = null,

    /// `usage` is the answer to `Runtime.getHeapUsage` and `counters` that to
    /// `Memory.getDOMCounters`. A number that is not there is an error and
    /// not zero, which would pass every gate.
    pub fn of(usage: std.json.Value, counters: std.json.Value, wasm: f64, total: f64) error{NoHeapUsage}!Memory {
        if (usage != .object or counters != .object) return error.NoHeapUsage;
        const script = trace.number(usage.object.get("usedSize")) orelse return error.NoHeapUsage;
        const dom = trace.number(usage.object.get("embedderHeapUsedSize")) orelse return error.NoHeapUsage;
        const nodes = trace.number(counters.object.get("nodes")) orelse return error.NoHeapUsage;
        if (script <= 0) return error.NoHeapUsage;
        return .{ .heap = script + dom, .dom = dom, .nodes = nodes, .wasm = wasm, .total = total };
    }
};

/// Decided before the first measurement and not from it: clearing 10,000 rows may leave no more
/// behind than the plain data of those rows, about 100 bytes each. Whoever keeps more keeps
/// something that was made to show them. A megabyte is that, in whole WebAssembly pages.
///
/// The limit has not changed since, but what it applies to has. At first (97cf827a) linear memory
/// could not grow by more than this either. dd398318 dropped that half: linear memory cannot shrink,
/// so what it has after clearing is the most that the page ever needed, whether or not the rows were
/// freed. Its peak growth is reported and not judged, which is to the advantage of targets that keep
/// their rows there.
pub const max_retained_bytes = 1024 * 1024;
pub const retained_rows = 10_000;

pub const Retained = struct {
    /// What the page heap has more than in the idle page.
    heap: f64,
    /// How much the linear memory of WebAssembly grew at its peak. Not judged.
    wasm_peak_growth: f64,
    ok: bool,

    /// The median of what each page kept over its own idle state. `idle` and `cleared` have the
    /// same pages in the same order, at least one.
    pub fn ofPages(gpa: std.mem.Allocator, idle: []const Memory, cleared: []const Memory) std.mem.Allocator.Error!Retained {
        const kept = try gpa.alloc(f64, idle.len);
        defer gpa.free(kept);
        for (kept, idle, cleared) |*out, before, after| out.* = after.heap - before.heap;
        const heap = stats.Summary.of(kept).?.median;
        for (kept, idle, cleared) |*out, before, after| out.* = after.wasm - before.wasm;
        return .judge(heap, stats.Summary.of(kept).?.median);
    }

    pub fn of(idle: Memory, cleared: Memory) Retained {
        return .judge(cleared.heap - idle.heap, cleared.wasm - idle.wasm);
    }

    fn judge(heap: f64, wasm_peak_growth: f64) Retained {
        return .{ .heap = heap, .wasm_peak_growth = wasm_peak_growth, .ok = heap <= max_retained_bytes };
    }
};

const testing = std.testing;

test "only the pinned browser is accepted" {
    try testing.expect(isPinnedBrowser("Chrome/158.0.8127.107"));
    for ([_][]const u8{ "Chrome/158.0.8127.108", "Chrome/157.0.8127.107", "Chrome/1580.0.0.0", "Chrome/158", "158.0.8127.107", "" }) |product| {
        try testing.expect(!isPinnedBrowser(product));
    }
}

test "only the heap can fail the gate, and linear memory does not make up for it" {
    const limit: f64 = max_retained_bytes;
    const idle: Memory = .{ .heap = 5e6, .wasm = 2e6 };
    try testing.expect(Retained.of(idle, idle).ok);
    try testing.expect(Retained.of(idle, .{ .heap = 5e6 + limit, .wasm = 2e6 }).ok);
    try testing.expect(!Retained.of(idle, .{ .heap = 5e6 + limit + 1, .wasm = 0 }).ok);
    // Linear memory never shrinks, so this page may have freed every row.
    const grown = Retained.of(idle, .{ .heap = 5e6, .wasm = 2e6 + 9 * limit });
    try testing.expect(grown.ok);
    try testing.expectEqual(9 * limit, grown.wasm_peak_growth);
}

test "retained memory is compared page by page" {
    const mib: f64 = max_retained_bytes;
    var idle: [5]Memory = undefined;
    var cleared: [5]Memory = undefined;
    for (&idle, [_]f64{ 10, 11, 12, 13, 14 }) |*page, heap| page.* = .{ .heap = heap * mib, .wasm = 0 };
    for (&cleared, [_]f64{ 12, 13, 12, 13, 16 }) |*page, heap| page.* = .{ .heap = heap * mib, .wasm = 0 };
    // The medians are only 1 MiB apart.
    const kept: Retained = try .ofPages(testing.allocator, &idle, &cleared);
    try testing.expectEqual(2 * mib, kept.heap);
    try testing.expect(!kept.ok);
}

test "a heap without a number is no heap of zero bytes" {
    var parsed = try std.json.parseFromSlice([]std.json.Value, testing.allocator,
        \\[{"usedSize":5,"embedderHeapUsedSize":2}, {"nodes":4}, {"usedSize":5}, {"embedderHeapUsedSize":2}, {"usedSize":0,"embedderHeapUsedSize":2}, 7]
    , .{ .parse_numbers = false });
    defer parsed.deinit();
    const usage = parsed.value[0];
    const counters = parsed.value[1];
    try testing.expectEqual(Memory{ .heap = 7, .dom = 2, .nodes = 4, .wasm = 3, .total = 9 }, try Memory.of(usage, counters, 3, 9));
    for (parsed.value[1..]) |wrong| try testing.expectError(error.NoHeapUsage, Memory.of(wrong, counters, 3, 9));
    try testing.expectError(error.NoHeapUsage, Memory.of(usage, usage, 3, 9));
}
