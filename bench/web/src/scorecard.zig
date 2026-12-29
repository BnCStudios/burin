//! The result of a run, as JSON and as a page of Markdown. Whatever is not there says why.

const std = @import("std");
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const gates = @import("gates.zig");
const labels = @import("labels.zig");
const noise = @import("noise.zig");
const plan = @import("plan.zig");
const stats = @import("stats.zig");
const Workload = @import("targets.zig").Workload;

/// 2: targets have a `workload`, and only those of the baseline's have ratios and a mean. What a
/// page keeps in WebAssembly memory is its `wasm_peak_growth` and is not judged.
/// 3: a cell that is too noisy to rank has no `relative`. Everything on the main thread counts as
/// work and not as waiting, so times can be longer than in 2.
pub const schema = 3;
pub const baseline = "vanillajs";

const ranking = std.fmt.comptimePrint("A median has an interval in which the true one is with 95% confidence. Where that is wider than {d}% to either side, for the target or for Vanilla JS, the cell is too noisy to rank and has no ratio here; the JSON has the samples. Where the two intervals touch, the ratio has a \u{2248} and either may be the faster one. With fewer than six samples there is no such interval, and the ratio has a question mark. This rule was fixed before the run. A mean over all operations is there only if none of its ratios is too noisy.", .{100 * noise.max_uncertainty});

pub const Status = enum { measured, failed_check, not_measured };

pub const Cell = struct {
    op: plan.Op,
    labels: labels.Variant = .ascii,
    status: Status,
    /// Why there is no number, unless there is one.
    detail: []const u8 = "",
    /// Milliseconds.
    total: ?stats.Summary = null,
    script_median: ?f64 = null,
    /// The median divided by that of the baseline. Null if one of them is too noisy.
    relative: ?f64 = null,
    /// What `relative` is worth.
    rank: ?noise.Rank = null,
    /// Samples taken again because the browser had lost a part of the trace.
    retaken: usize = 0,
    /// Samples taken again because the page still worked after the last commit.
    resettled: usize = 0,
    /// Samples whose last commit came before the last script or layout even after that. A cell
    /// with one has no ratio, because the operation may have taken longer than it says.
    unsettled: usize = 0,
    /// In the order in which they were taken.
    samples: []const f64 = &.{},
};

pub const Size = struct {
    script_bytes: u64 = 0,
    wasm_bytes: u64 = 0,
    /// The page itself and style sheets other than the shared one.
    other_bytes: u64 = 0,
    script_gzip: u64 = 0,
    wasm_gzip: u64 = 0,
    other_gzip: u64 = 0,
    files: []const []const u8 = &.{},

    pub fn raw(self: Size) u64 {
        return self.script_bytes + self.wasm_bytes + self.other_bytes;
    }

    pub fn gzip(self: Size) u64 {
        return self.script_gzip + self.wasm_gzip + self.other_gzip;
    }
};

pub const Startup = struct {
    /// Milliseconds from the start of the navigation until the page can be used.
    ready: ?stats.Summary = null,
    first_contentful_paint: ?stats.Summary = null,
    detail: []const u8 = "",
};

pub const MemoryStages = struct {
    samples: usize,
    idle: gates.Memory,
    after_1k: gates.Memory,
    after_updates: gates.Memory,
    after_10k: gates.Memory,
    cleared: gates.Memory,
    retained: gates.Retained,
};

pub const Target = struct {
    id: []const u8,
    name: []const u8,
    version: []const u8,
    source: []const u8,
    license: []const u8,
    workload: Workload = .keyed_table,
    /// Elements that the target makes for one row.
    elements_per_row: ?f64 = null,
    /// What a reader has to know before comparing it with the others.
    notes: []const []const u8 = &.{},
    cells: []Cell,
    /// Over the nine operations with ASCII labels, or null if one of them has no ratio that counts.
    geometric_mean: ?f64 = null,
    /// How many of those nine are too noisy for a ratio, never settled, or have too few samples to
    /// tell. The last kind counts for the mean, which then has a question mark.
    noisy_ratios: usize = 0,
    unsettled_ratios: usize = 0,
    unknown_ratios: usize = 0,
    size: ?Size = null,
    size_detail: []const u8 = "not part of this run",
    startup: ?Startup = null,
    memory: ?MemoryStages = null,
    memory_detail: []const u8 = "not part of this run",
};

pub const Scorecard = struct {
    schema: u32 = schema,
    suite: []const u8 = "burin bench/web",
    date: []const u8,
    burin_commit: []const u8,
    is_smoke: bool,
    browser: struct {
        product: []const u8,
        revision: []const u8,
        sandbox: bool,
        arguments: []const []const u8,
        rendering: []const u8,
    },
    host: Host,
    method: struct {
        samples: usize,
        memory_samples: usize,
        startup_samples: usize,
        viewport: [2]u32,
        device_pixel_ratio: f64,
        label_seed: u32,
        upstream: []const u8,
        deviations: []const []const u8,
    },
    memory_gate: struct {
        max_retained_bytes: u64 = gates.max_retained_bytes,
        rows: u64 = gates.retained_rows,
        rule: []const u8 = "Fixed before the first measurement: creating and clearing 10,000 rows may leave at most 1 MiB in the page heap over the idle page. That is about 100 bytes a row, the size of its plain data. WebAssembly linear memory is not judged, although the first version of this rule did. It cannot shrink, so it shows the most that a page ever needed, and not what it keeps.",
    } = .{},
    targets: []Target,

    /// Fills in what follows from the medians.
    pub fn finish(self: *Scorecard) void {
        const base = for (self.targets) |*target| {
            if (std.mem.eql(u8, target.id, baseline)) break target;
        } else null;
        for (self.targets) |*target| {
            var ratios: [std.enums.values(plan.Op).len]?f64 = @splat(null);
            target.noisy_ratios = 0;
            target.unsettled_ratios = 0;
            target.unknown_ratios = 0;
            for (target.cells) |*cell| {
                cell.relative = null;
                cell.rank = null;
                const against = base orelse continue;
                if (cell.status != .measured or target.workload != against.workload) continue;
                const counts = cell.labels == .ascii;
                const other = find(against.*, cell.op, cell.labels) orelse continue;
                if (other.status != .measured) continue;
                if (cell.unsettled > 0 or other.unsettled > 0) {
                    target.unsettled_ratios += @intFromBool(counts);
                    continue;
                }
                cell.rank = .of(cell.total.?, other.total.?);
                if (target == against and cell.rank == .undecided) cell.rank = .ranked;
                if (cell.rank != .noisy) cell.relative = cell.total.?.median / other.total.?.median;
                if (!counts) continue;
                target.noisy_ratios += @intFromBool(cell.rank == .noisy);
                target.unknown_ratios += @intFromBool(cell.rank == .unknown);
                ratios[@backingInt(cell.op)] = cell.relative;
            }
            target.geometric_mean = stats.geometricMean(&ratios);
        }
    }

    pub fn writeJson(self: *const Scorecard, w: *Writer) Writer.Error!void {
        try std.json.Stringify.value(self, .{ .whitespace = .indent_2 }, w);
        try w.writeByte('\n');
    }

    pub fn writeMarkdown(self: *const Scorecard, w: *Writer) Writer.Error!void {
        try w.print("# Burin web benchmark\n\nSchema {d}, {s}, Burin `{s}`{s}\n\n", .{ self.schema, self.date, self.burin_commit, if (self.is_smoke) ". **Smoke run: too few samples to compare anything.**" else "" });
        const b = self.browser;
        try w.print("- Browser: {s} ({s}), sandbox {s}, {s}\n", .{ b.product, b.revision, if (b.sandbox) "on" else "OFF", b.rendering });
        try self.host.write(w);
        const m = self.method;
        try w.print("- {d} samples for each cell, each in a new page; {d} x {d} CSS pixels, {d} device pixels for each; label seed {d}\n", .{ m.samples, m.viewport[0], m.viewport[1], m.device_pixel_ratio, m.label_seed });
        try w.print("- Method: {s}\n", .{m.upstream});

        try w.writeAll("\n## Time from the input to the end of the commit\n\nMedian in milliseconds, with the middle half of the samples in brackets. Targets that do the same work as Vanilla JS also have the ratio to it. The others have tables of their own.\n\n" ++ ranking ++ "\n");
        for (std.enums.values(Workload)) |workload| {
            if (!self.has(workload)) continue;
            try w.print("\n### {s}\n\n{s}\n\n| Operation |", .{ workload.title(), workload.description() });
            try self.heads(w, workload);
            for (std.enums.values(plan.Op)) |op| try self.row(w, workload, op, .ascii);
            if (self.isCompared(workload)) try self.means(w, workload);
            for (plan.utf8_ops) |op| try self.row(w, workload, op, .utf8);
        }
        try w.writeAll("\nThe last two rows of a table have labels that are not ASCII and do not count for a mean.\n");
        try self.reasons(w);

        try w.writeAll("\n## Script time\n\nMedian in milliseconds of the part of the above in which script ran, WebAssembly included.\n");
        for (std.enums.values(Workload)) |workload| {
            if (!self.has(workload)) continue;
            try w.print("\n### {s}\n\n| Operation |", .{workload.title()});
            try self.heads(w, workload);
            for (std.enums.values(plan.Op)) |op| {
                try w.print("| {s} |", .{op.title()});
                for (self.targets) |target| {
                    if (target.workload != workload) continue;
                    const cell: Cell = find(target, op, .ascii) orelse .{ .op = op, .status = .not_measured };
                    if (cell.script_median) |median| {
                        try w.print(" {d:.1}{s} |", .{ median, if (cell.unsettled > 0) " not settled" else "" });
                    } else try w.writeAll(" missing |");
                }
                try w.writeAll("\n");
            }
        }

        try w.writeAll("\n## Size and start\n\nThe size is the bytes of each different file that the page asks for, as staged on disk, without the style sheet that all targets share. It is not what went over the network: headers do not count, and a file that is asked for twice counts once. A start is a median with its 95% interval, over loads for which the targets take turns.\n");
        for (std.enums.values(Workload)) |workload| {
            if (self.has(workload)) try self.sizes(w, workload);
        }
        try w.writeByte('\n');
        for (self.targets) |target| {
            if (target.size == null) try w.print("- {s}, size: missing, {s}\n", .{ target.name, target.size_detail });
            const startup = target.startup orelse {
                try w.print("- {s}, start: missing, not part of this run\n", .{target.name});
                continue;
            };
            if (startup.detail.len > 0) try w.print("- {s}, start: missing, {s}\n", .{ target.name, startup.detail });
        }

        try w.print("\n## Memory\n\nMegabytes after garbage collection, as page heap + WebAssembly linear memory; medians of {d} pages. Each page goes through the columns from left to right.\n\n**Gate.** {s}\n", .{ m.memory_samples, self.memory_gate.rule });
        const floor: ?gates.Retained = for (self.targets) |target| {
            if (std.mem.eql(u8, target.id, baseline)) break if (target.memory) |memory| memory.retained else null;
        } else null;
        for (std.enums.values(Workload)) |workload| {
            if (self.has(workload)) try self.memories(w, workload, floor);
        }
        if (floor) |base| if (!base.ok) {
            try w.writeAll("\nVanilla JS holds no row after clearing and fails too. This benchmark does not find out what keeps that memory. The limit was fixed first and is not changed for it. Where the work is the same, the column after the gate says what a target keeps beyond Vanilla JS.\n");
        };

        try w.writeAll("\n## Targets\n\n");
        for (self.targets) |target| {
            try w.print("- **{s}** {s}. {s}. {s}. {s}.\n", .{ target.name, target.version, target.workload.title(), target.source, target.license });
            for (target.notes) |note| try w.print("  - {s}\n", .{note});
        }
        try w.writeAll("\n## Where this differs from upstream\n\n");
        for (m.deviations) |text| try w.print("- {s}\n", .{text});
    }

    fn has(self: *const Scorecard, workload: Workload) bool {
        return for (self.targets) |target| {
            if (target.workload == workload) break true;
        } else false;
    }

    /// Whether this is the work of the baseline.
    fn isCompared(self: *const Scorecard, workload: Workload) bool {
        return for (self.targets) |target| {
            if (std.mem.eql(u8, target.id, baseline)) break target.workload == workload;
        } else false;
    }

    fn sizes(self: *const Scorecard, w: *Writer, workload: Workload) Writer.Error!void {
        try w.print("\n### {s}\n\n| Target | Script | WebAssembly | Page | Total | Total gzipped | Usable after | First contentful paint | Elements for a row |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|\n", .{workload.title()});
        for (self.targets) |target| {
            if (target.workload != workload) continue;
            try w.print("| {s} |", .{target.name});
            if (target.size) |s| {
                try w.print(" {d} | {d} | {d} | {d} | {d} |", .{ s.script_bytes, s.wasm_bytes, s.other_bytes, s.raw(), s.gzip() });
            } else try w.writeAll(" missing | missing | missing | missing | missing |");
            const startup: Startup = target.startup orelse .{};
            for ([_]?stats.Summary{ startup.ready, startup.first_contentful_paint }) |summary| {
                const s = summary orelse {
                    try w.writeAll(" missing |");
                    continue;
                };
                try w.print(" {d:.1} ms", .{s.median});
                if (s.interval) |range| {
                    try w.print(" ({d:.1} to {d:.1})", .{ range.low, range.high });
                    if (noise.isNoisy(s.median, range)) try w.writeAll(", too noisy to compare");
                } else try w.writeAll("?");
                try w.writeAll(" |");
            }
            if (target.elements_per_row) |n| try w.print(" {d} |\n", .{n}) else try w.writeAll(" missing |\n");
        }
    }

    /// `floor` is what the baseline kept.
    fn memories(self: *const Scorecard, w: *Writer, workload: Workload, floor: ?gates.Retained) Writer.Error!void {
        const is_compared = self.isCompared(workload);
        try w.print("\n### {s}\n\n| Target | Idle | 1,000 rows | 10 updates | 10,000 rows | Cleared | Heap kept | Gate |{s} Peak growth of linear memory | DOM nodes kept |\n|---|---:|---:|---:|---:|---:|---:|---|---:|---:|{s}\n", .{ workload.title(), if (is_compared) " Heap kept over Vanilla JS |" else "", if (is_compared) "---:|" else "" });
        for (self.targets) |target| {
            if (target.workload != workload) continue;
            try w.print("| {s} |", .{target.name});
            const memory = target.memory orelse {
                try w.print(" missing: {s} | | | | | | not judged |{s} | |\n", .{ target.memory_detail, if (is_compared) " |" else "" });
                continue;
            };
            for ([_]gates.Memory{ memory.idle, memory.after_1k, memory.after_updates, memory.after_10k, memory.cleared }) |at| {
                try w.print(" {d:.2} + {d:.2} |", .{ megabytes(at.heap), megabytes(at.wasm) });
            }
            const kept = memory.retained;
            try w.print(" {d:.2} | {s} |", .{ megabytes(kept.heap), if (kept.ok) "pass" else "**FAIL**" });
            if (is_compared) if (floor) |base| try w.print(" {d:.2} |", .{megabytes(kept.heap - base.heap)}) else try w.writeAll(" missing |");
            try w.print(" {d:.2} | {d} |\n", .{ megabytes(kept.wasm_peak_growth), memory.cleared.nodes - memory.idle.nodes });
        }
    }

    fn heads(self: *const Scorecard, w: *Writer, workload: Workload) Writer.Error!void {
        for (self.targets) |target| if (target.workload == workload) try w.print(" {s} |", .{target.name});
        try w.writeAll("\n|---|");
        for (self.targets) |target| if (target.workload == workload) try w.writeAll("---:|");
        try w.writeAll("\n");
    }

    fn means(self: *const Scorecard, w: *Writer, workload: Workload) Writer.Error!void {
        try w.writeAll("| **Geometric mean of the ratios** |");
        for (self.targets) |target| {
            if (target.workload != workload) continue;
            if (target.geometric_mean) |mean| {
                try w.print(" **{d:.2}x**{s} |", .{ mean, if (target.unknown_ratios > 0) "?" else "" });
            } else if (target.noisy_ratios + target.unsettled_ratios > 0) {
                try w.print(" withheld: {d} too noisy, {d} not settled |", .{ target.noisy_ratios, target.unsettled_ratios });
            } else try w.writeAll(" missing: not every operation has a number |");
        }
        try w.writeAll("\n");
    }

    fn row(self: *const Scorecard, w: *Writer, workload: Workload, op: plan.Op, variant: labels.Variant) Writer.Error!void {
        try w.print("| {s}{s} |", .{ op.title(), if (variant == .utf8) ", not ASCII" else "" });
        for (self.targets) |target| {
            if (target.workload != workload) continue;
            const cell = find(target, op, variant) orelse {
                try w.writeAll(" missing |");
                continue;
            };
            switch (cell.status) {
                .failed_check => try w.writeAll(" failed its check |"),
                .not_measured => try w.writeAll(" missing |"),
                .measured => {
                    const s = cell.total.?;
                    try w.print(" {d:.1} [{d:.1}, {d:.1}]", .{ s.median, s.p25, s.p75 });
                    if (cell.rank) |rank| switch (rank) {
                        .ranked => try w.print(" {d:.2}x", .{cell.relative.?}),
                        .undecided => try w.print(" \u{2248}{d:.2}x", .{cell.relative.?}),
                        .noisy => try w.writeAll(" too noisy to rank"),
                        .unknown => try w.print(" {d:.2}x?", .{cell.relative.?}),
                    };
                    if (cell.unsettled > 0) try w.writeAll(" not settled");
                    try w.writeAll(" |");
                },
            }
        }
        try w.writeAll("\n");
    }

    fn reasons(self: *const Scorecard, w: *Writer) Writer.Error!void {
        for (self.targets) |target| for (target.cells) |cell| {
            if (cell.retaken > 0) try w.print("\n- {s}, {s}: {d} samples were taken again, because the browser had lost a part of the trace", .{ target.name, cell.op.title(), cell.retaken });
            if (cell.resettled > 0) try w.print("\n- {s}, {s}: {d} samples were taken again, because the page still worked after its last commit", .{ target.name, cell.op.title(), cell.resettled });
            if (cell.status != .measured) {
                try w.print("\n- {s}, {s}{s}: {s}, {s}", .{ target.name, cell.op.title(), if (cell.labels == .utf8) ", not ASCII" else "", if (cell.status == .failed_check) "failed its check" else "missing", cell.detail });
                continue;
            }
            if (cell.unsettled > 0) {
                try w.print("\n- {s}, {s}: {d} of {d} samples end with the last commit there was, before the last script or layout, so there is no ratio", .{ target.name, cell.op.title(), cell.unsettled, cell.samples.len });
            }
        };
        try w.writeAll("\n");
    }
};

pub const Host = struct {
    /// Null unless the driver is told to publish it.
    name: ?[]const u8 = null,
    system: []const u8,
    processor: []const u8,
    cpus: usize,
    memory_bytes: u64,
    load_before: []const u8,
    load_after: []const u8 = "",
    note: []const u8 = "",
    /// Over all rounds of timed samples, and for each operation.
    load: ?stats.Summary = null,
    compilers: ?stats.Summary = null,
    during: []const noise.Activity = &.{},

    fn write(self: Host, w: *Writer) Writer.Error!void {
        try w.writeAll("- Host: ");
        if (self.name) |name| try w.print("{s}, ", .{name});
        try w.print("{s}, {s}, {d} processors, {d:.1} GB\n- Load average before: {s}; after: {s}\n", .{ self.system, self.processor, self.cpus, @as(f64, @floatFromInt(self.memory_bytes)) / 1e9, self.load_before, self.load_after });
        if (self.load) |s| try w.print("- Load average while timing: median {d:.1}, from {d:.1} to {d:.1}\n", .{ s.median, s.min, s.max }) else try w.writeAll("- Load average while timing: unknown\n");
        if (self.compilers) |s| try w.print("- Zig compilers of others while timing: median {d}, from {d} to {d}\n", .{ s.median, s.min, s.max }) else try w.writeAll("- Zig compilers of others while timing: unknown\n");
        if (self.note.len > 0) try w.print("- {s}\n", .{self.note});
    }
};

fn megabytes(bytes: f64) f64 {
    return bytes / (1024 * 1024);
}

fn find(target: Target, op: plan.Op, variant: labels.Variant) ?Cell {
    return for (target.cells) |cell| {
        if (cell.op == op and cell.labels == variant) break cell;
    } else null;
}

const testing = std.testing;

fn testCells(arena: Allocator, factor: f64) ![]Cell {
    const cells = try arena.alloc(Cell, std.enums.values(plan.Op).len);
    for (cells, std.enums.values(plan.Op), 1..) |*cell, op, i| {
        const samples = try arena.alloc(f64, 6);
        @memset(samples, factor * @as(f64, @floatFromInt(i)));
        cell.* = .{ .op = op, .status = .measured, .total = stats.Summary.of(samples), .script_median = 0.5, .samples = samples };
    }
    return cells;
}

fn testCard(targets: []Target) Scorecard {
    return .{
        .date = "2027-01-01",
        .burin_commit = "abc",
        .is_smoke = false,
        .browser = .{ .product = "Chrome/1", .revision = "@r", .sandbox = true, .arguments = &.{}, .rendering = "software" },
        .host = .{ .name = "h", .system = "linux", .processor = "p", .cpus = 2, .memory_bytes = 1, .load_before = "1", .load_after = "2" },
        .method = .{ .samples = 1, .memory_samples = 1, .startup_samples = 1, .viewport = .{ 1, 1 }, .device_pixel_ratio = 1, .label_seed = 1, .upstream = "u", .deviations = &.{"d"} },
        .targets = targets,
    };
}

fn expectParts(text: []const u8, parts: []const []const u8) !void {
    for (parts) |part| if (std.mem.find(u8, text, part) == null) {
        std.debug.print("lacks {s}\n{s}\n", .{ part, text });
        return error.TestUnexpectedResult;
    };
}

fn testTarget(id: []const u8, cells: []Cell) Target {
    return .{ .id = id, .name = id, .version = "1", .source = "s", .license = "l", .cells = cells };
}

test "ratios and means follow from the medians" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget("slow", try testCells(arena, 3)), testTarget(baseline, try testCells(arena, 1)) };
    var card = testCard(&targets);
    card.finish();
    try testing.expectApproxEqAbs(3, targets[0].geometric_mean.?, 1e-9);
    try testing.expectApproxEqAbs(1, targets[1].geometric_mean.?, 1e-9);
    try testing.expectApproxEqAbs(3, targets[0].cells[4].relative.?, 1e-9);
}

test "a noisy cell is not ranked, and what was taken again or is missing says why" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, try testCells(arena, 1)), testTarget("other", try testCells(arena, 2)) };
    const wild = try arena.dupe(f64, &.{ 1, 6, 6, 6, 6, 9 });
    targets[1].cells[2].total = stats.Summary.of(wild);
    targets[1].cells[5].retaken = 2;
    targets[1].cells[5].status = .not_measured;
    const close = try arena.dupe(f64, &.{ 3.9, 4.1, 4.1, 4.1, 4.1, 4.2 });
    targets[1].cells[3].total = stats.Summary.of(close);
    var card = testCard(&targets);
    card.finish();
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{
        "| update every 10th of 1,000 | 3.0 [3.0, 3.0] 1.00x | 6.0 [6.0, 6.0] too noisy to rank |",
        "| select a row | 4.0 [4.0, 4.0] 1.00x | 4.1 [4.1, 4.1] \u{2248}1.03x |",
        "- other, remove a row: 2 samples were taken again",
        "- other, remove a row: missing",
        "- other, size: missing, not part of this run",
    });
    // The JSON has no ratio either, for a noisy target or against a noisy baseline.
    try testing.expectEqual(.noisy, targets[1].cells[2].rank.?);
    try testing.expectEqual(null, targets[1].cells[2].relative);
    targets[0].cells[4].total = stats.Summary.of(try arena.dupe(f64, wild));
    card.finish();
    var json: Writer.Allocating = .init(arena);
    try card.writeJson(&json.writer);
    const read = try std.json.parseFromSliceLeaky(std.json.Value, arena, json.written(), .{});
    for (read.object.get("targets").?.array.items) |target| for (target.object.get("cells").?.array.items) |cell| {
        const rank = cell.object.get("rank").?;
        const has_ratio = rank == .string and !std.mem.eql(u8, rank.string, "noisy");
        try testing.expectEqual(has_ratio, cell.object.get("relative").? != .null);
    };
    for (targets) |target| try testing.expectEqual(null, target.cells[4].relative);
}

test "a noisy ratio withholds the mean, and a single sample puts a question mark on it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, try testCells(arena, 1)), testTarget("noisy", try testCells(arena, 2)), testTarget("few", try testCells(arena, 2)) };
    const wild = try arena.dupe(f64, &.{ 1, 6, 6, 6, 6, 9 });
    targets[1].cells[2].total = stats.Summary.of(wild);
    targets[2].cells[3].total = stats.Summary.of(wild[1..2]);
    var card = testCard(&targets);
    card.finish();
    try testing.expect(targets[1].geometric_mean == null);
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{ "| **1.00x** | withheld: 1 too noisy, 0 not settled | **1.94x**? |", "6.0 [6.0, 6.0] 1.50x? |" });
}

test "a cell that never settled has no ratio, for the target or for everybody" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, try testCells(arena, 1)), testTarget("late", try testCells(arena, 0.5)) };
    targets[1].cells[0].unsettled = 1;
    targets[1].cells[1].resettled = 2;
    var card = testCard(&targets);
    card.finish();
    try testing.expect(targets[1].cells[0].relative == null and targets[1].cells[1].relative != null);
    try testing.expect(targets[1].geometric_mean == null);
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{
        "| create 1,000 rows | 1.0 [1.0, 1.0] 1.00x | 0.5 [0.5, 0.5] not settled |",
        "| **1.00x** | withheld: 0 too noisy, 1 not settled |",
        "| create 1,000 rows | 0.5 | 0.5 not settled |\n| replace 1,000 rows | 0.5 | 0.5 |",
        "- late, create 1,000 rows: 1 of 6 samples end with the last commit",
        "- late, replace 1,000 rows: 2 samples were taken again, because the page still worked",
    });
    targets[1].cells[0].unsettled = 0;
    targets[0].cells[0].unsettled = 1;
    card.finish();
    try testing.expect(targets[1].cells[0].relative == null);
    try testing.expect(targets[1].geometric_mean == null and targets[0].geometric_mean == null);
}

test "other work gets a table of its own, without a ratio or a mean" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget("drawn", try testCells(arena, 0.1)), testTarget("table", try testCells(arena, 2)), testTarget(baseline, try testCells(arena, 1)), testTarget("boxes", try testCells(arena, 0.5)) };
    targets[0].workload = .canvas;
    targets[3].workload = .other_dom;
    var card = testCard(&targets);
    card.finish();
    for ([_]usize{ 0, 3 }) |other| {
        try testing.expect(targets[other].geometric_mean == null);
        for (targets[other].cells) |cell| try testing.expect(cell.relative == null and cell.rank == null);
    }
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{
        "| Operation | table | vanillajs |\n|---|---:|---:|\n| create 1,000 rows | 2.0 [2.0, 2.0] 2.00x | 1.0 [1.0, 1.0] 1.00x |\n",
        "| Operation | boxes |\n|---|---:|\n| create 1,000 rows | 0.5 [0.5, 0.5] |\n",
        "| Operation | drawn |\n|---|---:|\n| create 1,000 rows | 0.1 [0.1, 0.1] |\n",
    });
    try testing.expectEqual(1, std.mem.count(u8, out.written(), "Geometric mean"));
}

test "size and memory have a table for each kind of work, and only the first compares" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget("drawn", &.{}), testTarget(baseline, &.{}), testTarget("boxes", &.{}), testTarget("table", &.{}) };
    targets[0].workload = .canvas;
    targets[2].workload = .other_dom;
    const idle: gates.Memory = .{ .heap = 1 << 20, .wasm = 0 };
    const more: gates.Memory = .{ .heap = 3 << 19, .wasm = 0 };
    for (targets[0..3]) |*target| {
        target.memory = .{ .samples = 1, .idle = idle, .after_1k = more, .after_updates = more, .after_10k = more, .cleared = more, .retained = .of(idle, more) };
        target.size = .{ .script_bytes = 5 };
    }
    var card = testCard(&targets);
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    const text = out.written();
    const size = text[std.mem.find(u8, text, "## Size and start").?..std.mem.find(u8, text, "## Memory").?];
    const memory = text[std.mem.find(u8, text, "## Memory").?..std.mem.find(u8, text, "## Targets").?];
    for ([_][]const u8{ size, memory }) |section| {
        var parts = std.mem.splitSequence(u8, section, "\n### ");
        _ = parts.next();
        for ([_][]const []const u8{ &.{ baseline, "table" }, &.{"boxes"}, &.{"drawn"} }) |names| {
            const part = parts.next().?;
            var rows: usize = 0;
            var columns: ?usize = null;
            var lines = std.mem.splitScalar(u8, part, '\n');
            while (lines.next()) |line| if (std.mem.startsWith(u8, line, "|")) {
                const count = std.mem.countScalar(u8, line, '|');
                try testing.expectEqual(columns orelse count, count);
                columns = count;
                rows += 1;
            };
            try testing.expectEqual(names.len + 2, rows);
            for (names) |name| try expectParts(part, &.{try std.fmt.allocPrint(arena, "\n| {s} |", .{name})});
            const compares = std.mem.find(u8, part, "Heap kept over Vanilla JS") != null;
            try testing.expectEqual(section.ptr == memory.ptr and names.len == 2, compares);
        }
        try testing.expectEqual(null, parts.next());
    }
    try expectParts(memory, &.{ "| 0.50 | pass | 0.00 | 0.00 | 0 |", "| 0.50 | pass | 0.00 | 0 |" });
    // Without the baseline nothing is compared.
    targets[1].id = "other";
    out.clearRetainingCapacity();
    try card.writeMarkdown(&out.writer);
    try testing.expectEqual(null, std.mem.find(u8, out.written(), "over Vanilla JS |"));
}

test "starts have their interval, and the host has no name unless it is given" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, &.{}), testTarget("wild", &.{}), testTarget("few", &.{}) };
    for (&targets, [_][]const f64{ &.{ 98, 100, 100, 100, 100, 104 }, &.{ 98, 100, 100, 100, 100, 150 }, &.{ 99, 101 } }) |*target, samples| {
        target.startup = .{ .ready = .of(try arena.dupe(f64, samples)) };
    }
    var card = testCard(&targets);
    card.host.name = null;
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{ "| 100.0 ms (98.0 to 104.0) |", "| 100.0 ms (98.0 to 150.0), too noisy to compare |", "| 100.0 ms? |", "- Host: linux, p, 2 processors" });
    card.host.name = "tower";
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{"- Host: tower, linux, p,"});
}

test "a cell without a number shows its reason, has no ratio and leaves no mean" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, try testCells(arena, 1)), testTarget("wrong", try testCells(arena, 0.1)) };
    targets[1].cells[4] = .{ .op = .swap_rows, .status = .failed_check, .detail = "row 2 has id 2 instead of 999" };
    targets[1].memory_detail = "it crashed";
    var card = testCard(&targets);
    card.finish();
    try testing.expect(targets[1].geometric_mean == null);
    try testing.expect(targets[1].cells[4].relative == null);
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{
        "| swap rows 2 and 999 | 5.0 [5.0, 5.0] 1.00x | failed its check |",
        "- wrong, swap rows 2 and 999: failed its check, row 2 has id 2 instead of 999",
        "| **1.00x** | missing: not every operation has a number |",
        "| wrong | missing: it crashed |",
        "sandbox on",
    });
    // Everything is missing from everybody when the baseline has no number.
    targets[0].cells[0] = .{ .op = .create_1k, .status = .not_measured, .detail = "gone" };
    card.finish();
    try testing.expect(targets[1].cells[0].relative == null);
    try testing.expect(targets[0].geometric_mean == null);
}

test "the memory gate shows in the table, and linear memory is not part of it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{ testTarget(baseline, &.{}), testTarget("grown", &.{}), testTarget("bad", &.{}) };
    const idle: gates.Memory = .{ .heap = 1 << 20, .wasm = 1 << 20 };
    const more: gates.Memory = .{ .heap = 1 << 20, .nodes = 5, .wasm = 9 << 20 };
    const kept: gates.Memory = .{ .heap = 3 << 20, .wasm = 1 << 20 };
    for (&targets, [_]gates.Memory{ idle, more, kept }) |*target, cleared| target.memory = .{
        .samples = 1,
        .idle = idle,
        .after_1k = more,
        .after_updates = more,
        .after_10k = more,
        .cleared = cleared,
        .retained = .of(idle, cleared),
    };
    var card = testCard(&targets);
    var out: Writer.Allocating = .init(arena);
    try card.writeMarkdown(&out.writer);
    try expectParts(out.written(), &.{ "| 0.00 | pass | 0.00 | 0.00 | 0 |", "| 0.00 | pass | 0.00 | 8.00 | 5 |", "| 2.00 | **FAIL** | 2.00 | 0.00 | 0 |" });
}

test "the JSON says which schema it follows" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var targets = [_]Target{testTarget(baseline, try testCells(arena, 1))};
    var card = testCard(&targets);
    card.finish();
    var out: Writer.Allocating = .init(arena);
    try card.writeJson(&out.writer);
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, out.written(), .{});
    try testing.expectEqual(schema, value.object.get("schema").?.integer);
    try testing.expectEqual(true, value.object.get("browser").?.object.get("sandbox").?.bool);
    const cell = value.object.get("targets").?.array.items[0].object.get("cells").?.array.items[0].object;
    try testing.expectEqualStrings("create_1k", cell.get("op").?.string);
}
