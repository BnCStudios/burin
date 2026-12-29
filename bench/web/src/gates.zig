//! What has to hold before a number counts.

const std = @import("std");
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
/// The heap and the linear memory are judged one by one, so that one cannot hide the other.
pub const max_retained_bytes = 1024 * 1024;
pub const retained_rows = 10_000;

pub const Retained = struct {
    heap: f64,
    wasm: f64,
    heap_ok: bool,
    wasm_ok: bool,
    ok: bool,

    pub fn of(idle: Memory, cleared: Memory) Retained {
        const heap = cleared.heap - idle.heap;
        const wasm = cleared.wasm - idle.wasm;
        const heap_ok = heap <= max_retained_bytes;
        const wasm_ok = wasm <= max_retained_bytes;
        return .{ .heap = heap, .wasm = wasm, .heap_ok = heap_ok, .wasm_ok = wasm_ok, .ok = heap_ok and wasm_ok };
    }
};

const testing = std.testing;

test "only the pinned browser is accepted" {
    try testing.expect(isPinnedBrowser("Chrome/158.0.8127.107"));
    for ([_][]const u8{ "Chrome/158.0.8127.108", "Chrome/157.0.8127.107", "Chrome/1580.0.0.0", "Chrome/158", "158.0.8127.107", "" }) |product| {
        try testing.expect(!isPinnedBrowser(product));
    }
}

test "retained memory: either kind alone can fail the gate" {
    const limit: f64 = max_retained_bytes;
    const idle: Memory = .{ .heap = 5e6, .wasm = 2e6 };
    try testing.expect(Retained.of(idle, idle).ok);
    try testing.expect(Retained.of(idle, .{ .heap = 5e6 + limit, .wasm = 2e6 + limit }).ok);
    const heap = Retained.of(idle, .{ .heap = 5e6 + limit + 1, .wasm = 2e6 });
    try testing.expect(!heap.ok and !heap.heap_ok and heap.wasm_ok);
    const wasm = Retained.of(idle, .{ .heap = 5e6, .wasm = 2e6 + limit + 65536 });
    try testing.expect(!wasm.ok and wasm.heap_ok and !wasm.wasm_ok);
    // A smaller heap does not make up for linear memory.
    try testing.expect(!Retained.of(idle, .{ .heap = 0, .wasm = 2e6 + 2 * limit }).ok);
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
