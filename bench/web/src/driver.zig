//! Runs the operations in Chromium and writes the scorecard.
//!
//! First every operation of every target is checked without a clock. Only what passed is timed,
//! and the rows are compared again after each sample.

const std = @import("std");
const core = @import("core");
const loupe = @import("loupe");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Page = loupe.Page;
const Model = core.model.Model;
const Op = core.plan.Op;
const Variant = core.labels.Variant;
const Target = core.targets.Target;
const scorecard = core.scorecard;

const usage =
    \\Usage: zig build bench-web -- [options]
    \\  --smoke             two samples of everything, to see whether it works
    \\  --samples N         samples of each operation (default 15, as upstream)
    \\  --targets a,b       only these; the baseline "vanillajs" is needed for ratios
    \\  --ops a,b           only these operations, and no size, start or memory
    \\  --no-ops            only size, start and memory
    \\  --out DIR           where scorecard.json and scorecard.md go, from bench/web (default
    \\                      zig-out/results; the audit refuses them elsewhere in the repository)
    \\  --commit SHA        Burin's commit for the scorecard (default: asks git)
    \\  --note TEXT         something to know about the machine
    \\  --host-name         put the name of the machine in the scorecard
    \\
;

const viewport = .{ 1280, 800 };
const pixel_ratio = 1;
/// Most of upstream's arguments. loupe adds `--headless`, a profile of its own and SwiftShader.
const browser_args = [_][]const u8{
    "--js-flags=--expose-gc",
    "--disable-features=Translate,PrivacySandboxSettings4,IPH_SidePanelGenericMenuFeature",
    "--no-default-browser-check",
    // Answers `measureUserAgentSpecificMemory` at once instead of after ten seconds.
    "--enable-blink-features=ForceEagerMeasureMemory",
};
/// Upstream's four, and `v8.execute` and `v8` for work that shows up in no other. An event is
/// recorded if any one of its categories is on. In Chromium 158.0.8127.107 and its V8:
///   - `devtools.timeline`: EventDispatch, FunctionCall, TimerFire, FireAnimationFrame, Layout,
///     TimeStamp, and EvaluateScript of a page.
///   - `devtools.timeline,v8`: MajorGC and MinorGC (`Heap::DevToolsTraceEventScope`, src/heap/heap.cc).
///   - `v8,devtools.timeline`: v8.evaluateModule.
///   - `disabled-by-default-devtools.timeline`: RunTask, around every task of a thread, Commit
///     (cc/base/devtools_instrumentation.h), and EvaluateScript of `Runtime.evaluate`
///     (src/inspector/v8-runtime-agent-impl.cc).
///   - `v8.execute`: RunMicrotasks (src/execution/microtask-queue.cc).
///   - `v8`: V8.Execute (src/api/api.cc).
const trace_categories = [_][]const u8{
    "blink.user_timing",                     "devtools.timeline",
    "disabled-by-default-devtools.timeline", "disabled-by-default-v8.cpu_profiler",
    "v8.execute",                            "v8",
};

const two_frames = "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(null))))";

const Options = struct {
    chrome: []const u8 = "",
    sites: []const u8 = "",
    out: []const u8 = "zig-out/results",
    commit: ?[]const u8 = null,
    targets: ?[]const u8 = null,
    ops: ?[]const u8 = null,
    note: []const u8 = "",
    samples: usize = 15,
    smoke: bool = false,
    @"no-ops": bool = false,
    @"host-name": bool = false,
    help: bool = false,

    fn parse(args: []const []const u8) !Options {
        var self: Options = .{};
        var i: usize = 0;
        next: while (i < args.len) : (i += 1) {
            inline for (comptime std.meta.fieldNames(Options)) |name| if (std.mem.eql(u8, args[i], "--" ++ name)) {
                const field = &@field(self, name);
                if (@TypeOf(field.*) == bool) {
                    field.* = true;
                } else {
                    i += 1;
                    if (i == args.len) return error.MissingValue;
                    field.* = if (@TypeOf(field.*) == usize) try std.fmt.parseInt(usize, args[i], 10) else args[i];
                }
                continue :next;
            };
            return error.UnknownOption;
        }
        if (self.smoke) self.samples = 2;
        if (self.samples == 0) return error.NoSamples;
        if (self.ops != null and self.@"no-ops") return error.NothingToDo;
        if (self.ops) |list| if (core.plan.unknownName(list, std.meta.fieldNames(Op)) != null) return error.UnknownOperation;
        var ids: [core.targets.all.len][]const u8 = undefined;
        for (&ids, &core.targets.all) |*id, *target| id.* = target.id;
        if (self.targets) |list| if (core.plan.unknownName(list, &ids) != null) return error.UnknownTarget;
        return self;
    }
};

/// One cell while it is being measured.
const Entry = struct {
    target: *const Target,
    op: Op,
    variant: Variant,
    status: scorecard.Status = .measured,
    detail: []const u8 = "",
    totals: std.ArrayList(f64) = .empty,
    scripts: std.ArrayList(f64) = .empty,
    unsettled: usize = 0,
    resettled: usize = 0,
    retaken: usize = 0,

    fn fail(self: *Entry, status: scorecard.Status, detail: []const u8) void {
        self.status = status;
        self.detail = detail;
    }
};

/// Collects what the browser traces, and nothing else, because 10,000 rows make many events.
const Tracer = struct {
    gpa: Allocator,
    events: std.ArrayList(core.trace.Event) = .empty,
    is_done: bool = false,
    is_whole: bool = false,

    fn onEvent(context: *anyopaque, _: *Page, method: []const u8, params: ?std.json.Value) anyerror!void {
        const self: *Tracer = @ptrCast(@alignCast(context));
        if (std.mem.eql(u8, method, "Tracing.tracingComplete")) {
            self.is_done = true;
            self.is_whole = core.trace.isWhole(params);
        } else if (std.mem.eql(u8, method, "Tracing.dataCollected")) {
            const list = (params orelse return).object.get("value") orelse return;
            for (list.array.items) |value| if (core.trace.Event.parse(value)) |event| try self.events.append(self.gpa, event);
        }
    }
};

const Runner = struct {
    gpa: Allocator,
    /// For what the scorecard keeps.
    arena: Allocator,
    io: Io,
    browser: *loupe.Browser,
    server: *loupe.Server,
    sites: Io.Dir,
    log: *Io.Writer,

    fn say(self: *Runner, comptime format: []const u8, args: anytype) void {
        self.log.print(format ++ "\n", args) catch {};
        self.log.flush() catch {};
    }

    fn openPage(self: *Runner, scratch: Allocator, target: *const Target, variant: Variant) !Page {
        var page = try self.browser.openPage();
        errdefer page.deinit();
        page.timeout_ms = 120_000;
        try page.setViewport(viewport[0], viewport[1], pixel_ratio);
        _ = try page.call(scratch, "Page.addScriptToEvaluateOnNewDocument", .{ .source = try core.page.script(scratch, target) });
        const path = try std.fmt.allocPrint(scratch, "/{s}-{t}/index.html", .{ target.id, variant });
        try page.navigate(try self.server.url(scratch, path));
        _ = self.value(&page, scratch, f64, "__bench.whenReady()") catch |err| {
            for (page.errors() catch &.{}) |found| self.say("    {s} says: {s}", .{ target.id, found.text });
            return err;
        };
        return page;
    }

    fn value(self: *Runner, page: *Page, scratch: Allocator, comptime T: type, expression: []const u8) !T {
        const json = page.evalJson(expression) catch |err| {
            if (err == error.ScriptFailed) self.say("    script failed: {s}", .{page.problem()});
            return err;
        };
        defer self.gpa.free(json);
        return std.json.parseFromSliceLeaky(T, scratch, json, .{ .allocate = .alloc_always });
    }

    /// Where a person would click for an action.
    fn point(self: *Runner, page: *Page, scratch: Allocator, action: core.model.Action) ![2]f64 {
        const expression = switch (action) {
            .button => |button| try std.fmt.allocPrint(scratch, "__bench.point('button', '{t}')", .{button}),
            .select => |position| try std.fmt.allocPrint(scratch, "__bench.point('label', {d})", .{position - 1}),
            .remove => |position| try std.fmt.allocPrint(scratch, "__bench.point('cross', {d})", .{position - 1}),
        };
        return self.value(page, scratch, [2]f64, expression);
    }

    fn waitFor(self: *Runner, page: *Page, scratch: Allocator, model: *const Model) !void {
        _ = try self.value(page, scratch, usize, try std.fmt.allocPrint(scratch, "__bench.shows({d})", .{model.rows.items.len}));
    }

    /// Clicks, and waits until the page had two frames with the expected number of rows.
    fn act(self: *Runner, page: *Page, scratch: Allocator, model: *Model, action: core.model.Action) !void {
        const at = try self.point(page, scratch, action);
        try page.clickPoint(at[0], at[1]);
        try model.apply(self.gpa, action);
        try self.waitFor(page, scratch, model);
    }

    /// What is wrong with the rows in the page, or null.
    fn fault(self: *Runner, page: *Page, scratch: Allocator, model: *const Model) !?[]const u8 {
        const seen = try self.value(page, scratch, []const core.model.Seen, "__bench.read()");
        if (model.check(seen)) |found| return try std.fmt.allocPrint(self.arena, "{f}", .{found});
        const errors = try page.errors();
        if (errors.len > 0) return try std.fmt.allocPrint(self.arena, "the page reported an error: {s}", .{errors[0].text});
        return null;
    }

    /// The operation once without a clock, with everything looked at in between.
    fn check(self: *Runner, entry: *Entry, elements: *?f64) !void {
        var scratch_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        var page = try self.openPage(scratch, entry.target, entry.variant);
        defer page.deinit();
        var model: Model = .{ .variant = entry.variant };
        defer model.deinit(self.gpa);
        for (entry.op.setup()) |action| {
            try self.act(&page, scratch, &model, action);
            if (try self.fault(&page, scratch, &model)) |text| {
                return entry.fail(.failed_check, try std.fmt.allocPrint(self.arena, "before the operation, {s}", .{text}));
            }
        }
        const has_dom = entry.target.layout != null;
        const before = if (has_dom) blk: {
            _ = try self.value(&page, scratch, usize, "__bench.stash()");
            break :blk null;
        } else try self.view(&page, scratch, &model);
        if (before) |*seen| if (core.canvas.check(&seen.picture, seen.list, seen.rows)) |found| {
            return entry.fail(.failed_check, try std.fmt.allocPrint(self.arena, "in the picture before the operation, {f}", .{found}));
        };
        const all_elements = "document.querySelectorAll('*').length";
        const elements_before = try self.value(&page, scratch, f64, all_elements);
        try self.act(&page, scratch, &model, entry.op.timed());
        if (try self.fault(&page, scratch, &model)) |text| return entry.fail(.failed_check, text);
        if (has_dom) {
            const identity = try self.value(&page, scratch, core.model.Identity, "__bench.identity()");
            if (!identity.isKeyed()) return entry.fail(.failed_check, try std.fmt.allocPrint(self.arena, "not keyed: {d} rows kept their element, {d} got another one, and {d} new rows took over an old one", .{ identity.kept, identity.remade, identity.recycled }));
        } else {
            const after = try self.view(&page, scratch, &model);
            const changed = differences(before.?.picture, after.picture);
            self.say("    {d} pixels changed, with {d} rows in view", .{ changed, after.list.labels.len });
            if (changed == 0) return entry.fail(.failed_check, "no pixel of the canvas changed");
            const found = core.canvas.check(&after.picture, after.list, after.rows) orelse
                core.canvas.compare(&before.?.picture, &after.picture, before.?.list, after.list, before.?.rows, after.rows);
            if (found) |fault_seen| return entry.fail(.failed_check, try std.fmt.allocPrint(self.arena, "in the picture, {f}", .{fault_seen}));
        }
        if (entry.op == .create_1k and entry.variant == .ascii) elements.* = (try self.value(&page, scratch, f64, all_elements) - elements_before) / 1000;
    }

    /// What a canvas shows, and what it should.
    const View = struct { picture: loupe.png.Picture, list: core.canvas.List, rows: []const core.canvas.Shown };

    fn view(self: *Runner, page: *Page, scratch: Allocator, model: *const Model) !View {
        const taken = try self.picture(page, scratch);
        return .{ .picture = taken, .list = try self.value(page, scratch, core.canvas.List, "__bench.list()"), .rows = try core.canvas.Shown.of(scratch, model) };
    }

    fn picture(self: *Runner, page: *Page, scratch: Allocator) !loupe.png.Picture {
        // Away from everything that changes under the pointer.
        _ = try page.call(scratch, "Input.dispatchMouseEvent", .{ .type = "mouseMoved", .x = 5, .y = 5 });
        _ = try self.value(page, scratch, ?bool, two_frames);
        const png = try page.screenshotPng();
        defer self.gpa.free(png);
        return (try loupe.png.Picture.read(scratch, png)) orelse error.BadPicture;
    }

    /// `patience` is how often to wait for the page after the action.
    fn sample(self: *Runner, entry: *Entry, patience: usize) !?core.trace.Timing {
        var scratch_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        var page = try self.openPage(scratch, entry.target, entry.variant);
        defer page.deinit();
        var model: Model = .{ .variant = entry.variant };
        defer model.deinit(self.gpa);
        for (entry.op.setup()) |action| try self.act(&page, scratch, &model, action);

        const action = entry.op.timed();
        const at = try self.point(&page, scratch, action);
        var tracer: Tracer = .{ .gpa = scratch };
        try page.addObserver(.{ .context = &tracer, .onEvent = Tracer.onEvent });
        defer page.removeObserver(&tracer);
        try self.record(&page, scratch, entry, &tracer, at, patience);
        if (!tracer.is_whole) return error.TraceIncomplete;

        try model.apply(self.gpa, action);
        if (try self.fault(&page, scratch, &model)) |text| {
            entry.fail(.failed_check, try std.fmt.allocPrint(self.arena, "in sample {d}, {s}", .{ entry.totals.items.len + 1, text }));
            return null;
        }
        return try core.trace.measure(tracer.events.items, if (entry.target.layout == null) .next_frame else .until_quiet);
    }

    /// Clicks and traces what comes of it, on a processor made slower for that.
    fn record(self: *Runner, page: *Page, scratch: Allocator, entry: *const Entry, tracer: *Tracer, at: [2]f64, patience: usize) !void {
        const slowdown = entry.op.slowdown();
        if (slowdown > 1) _ = try page.call(scratch, "Emulation.setCPUThrottlingRate", .{ .rate = slowdown });
        defer if (slowdown > 1) if (page.call(scratch, "Emulation.setCPUThrottlingRate", .{ .rate = 1 })) |_| {} else |err| {
            self.say("    the processor of {s} stays slow: {t}", .{ entry.target.id, err });
        };
        _ = try page.call(scratch, "Tracing.start", .{
            .transferMode = "ReportEvents",
            .traceConfig = .{ .includedCategories = trace_categories, .excludedCategories = [_][]const u8{"*"} },
        });
        // Tracing belongs to the whole browser. Left on, it would fail every sample after this one.
        errdefer stopTracing(page, scratch, tracer) catch {};
        try self.rest(page, 50);
        _ = try self.value(page, scratch, ?bool, core.trace.probe("(window.gc({ type: 'major', execution: 'sync', flavor: 'last-resort' }), null)"));
        try page.clickPoint(at[0], at[1]);
        // The page answers only between its tasks, so each answer means that a frame that had
        // begun is committed. The mark in the question keeps it out of the timing.
        for (0..patience) |_| {
            try self.rest(page, 50);
            _ = try self.value(page, scratch, i64, core.trace.probe("0"));
        }
        // A page that always draws can be further behind than that, waiting for the GPU process.
        if (entry.target.layout == null) _ = try self.value(page, scratch, ?bool, core.trace.probe(two_frames));
        try stopTracing(page, scratch, tracer);
    }

    fn stopTracing(page: *Page, scratch: Allocator, tracer: *Tracer) !void {
        if (tracer.is_done) return;
        _ = try page.call(scratch, "Tracing.end", struct {}{});
        while (!tracer.is_done) if (!try page.pump(page.timeout_ms)) return error.TraceLost;
    }

    /// One sample, again if the browser lost a part of the trace or the page was not done. After
    /// the last attempt a sample of a page that is still not done stays, and says so.
    fn sampleWhole(self: *Runner, entry: *Entry) !void {
        const attempts = 3;
        const number = entry.totals.items.len + 1;
        for (1..attempts + 1) |attempt| {
            const timing = self.sample(entry, 3 * attempt) catch |err| {
                if (err == error.TraceIncomplete and attempt < attempts) {
                    entry.retaken += 1;
                    self.say("  {t} {s}: the trace of sample {d} is incomplete, again", .{ entry.op, entry.target.id, number });
                    continue;
                }
                return entry.fail(.not_measured, try std.fmt.allocPrint(self.arena, "sample {d} stopped with {t}", .{ number, err }));
            } orelse return;
            if (!timing.is_settled and attempt < attempts) {
                entry.resettled += 1;
                self.say("  {t} {s}: the page still worked after the last commit of sample {d}, again", .{ entry.op, entry.target.id, number });
                continue;
            }
            try entry.totals.append(self.arena, timing.total);
            try entry.scripts.append(self.arena, timing.script);
            entry.unsettled += @intFromBool(!timing.is_settled);
            return;
        }
    }

    /// Lets time pass, and reads what the page sends meanwhile.
    fn rest(self: *Runner, page: *Page, ms: i64) !void {
        const started: Io.Timestamp = .now(self.io, .awake);
        while (true) {
            const passed: i64 = @intCast(@divTrunc(started.durationTo(.now(self.io, .awake)).nanoseconds, std.time.ns_per_ms));
            if (passed >= ms) return;
            _ = try page.pump(@intCast(ms - passed));
        }
    }

    fn memoryOf(self: *Runner, page: *Page, scratch: Allocator) !core.gates.Memory {
        // The heap stays as it is after the third.
        for (0..4) |_| {
            _ = try page.call(scratch, "HeapProfiler.collectGarbage", struct {}{});
            try self.rest(page, 50);
        }
        const heap = try page.call(scratch, "Runtime.getHeapUsage", struct {}{});
        const wasm = try self.value(page, scratch, f64, "__bench.wasmBytes()");
        const total = try self.value(page, scratch, f64, "performance.measureUserAgentSpecificMemory().then((r) => r.bytes)");
        const counters = try page.call(scratch, "Memory.getDOMCounters", struct {}{});
        return .of(heap, counters, wasm, total);
    }

    fn memory(self: *Runner, target: *const Target, samples: usize) !scorecard.MemoryStages {
        const Stage = enum { idle, after_1k, after_updates, after_10k, cleared };
        const count = std.enums.values(Stage).len;
        var all: [count]std.ArrayList(core.gates.Memory) = @splat(.empty);
        for (0..samples) |_| {
            var scratch_state: std.heap.ArenaAllocator = .init(self.gpa);
            defer scratch_state.deinit();
            const scratch = scratch_state.allocator();
            var page = try self.openPage(scratch, target, .ascii);
            defer page.deinit();
            var model: Model = .{};
            defer model.deinit(self.gpa);
            for (std.enums.values(Stage)) |stage| {
                const started: Io.Timestamp = .now(self.io, .awake);
                switch (stage) {
                    .idle => {},
                    .after_1k => try self.act(&page, scratch, &model, .{ .button = .run }),
                    .after_updates => for (0..10) |_| try self.act(&page, scratch, &model, .{ .button = .update }),
                    .after_10k => try self.act(&page, scratch, &model, .{ .button = .runlots }),
                    .cleared => try self.act(&page, scratch, &model, .{ .button = .clear }),
                }
                const found = try self.memoryOf(&page, scratch);
                try all[@backingInt(stage)].append(self.arena, found);
                self.say("    {s} {t}: {d:.0} ({d:.0} of the DOM) + {d:.0} bytes, {d} nodes, after {d} ms", .{ target.id, stage, found.heap, found.dom, found.wasm, found.nodes, started.durationTo(.now(self.io, .awake)).toMilliseconds() });
                if (try self.fault(&page, scratch, &model)) |text| {
                    self.say("    {s}: {s}", .{ target.id, text });
                    return error.WrongRows;
                }
            }
        }
        var stages: [count]core.gates.Memory = undefined;
        for (&stages, &all) |*out, *list| out.* = .{
            .heap = try medianOf(self.arena, list.items, "heap"),
            .dom = try medianOf(self.arena, list.items, "dom"),
            .nodes = try medianOf(self.arena, list.items, "nodes"),
            .wasm = try medianOf(self.arena, list.items, "wasm"),
            .total = try medianOf(self.arena, list.items, "total"),
        };
        return .{
            .samples = samples,
            .idle = stages[0],
            .after_1k = stages[1],
            .after_updates = stages[2],
            .after_10k = stages[3],
            .cleared = stages[4],
            .retained = try .ofPages(self.gpa, all[@backingInt(Stage.idle)].items, all[@backingInt(Stage.cleared)].items),
        };
    }

    const Loads = struct {
        ready: std.ArrayList(f64) = .empty,
        painted: std.ArrayList(f64) = .empty,
        failure: ?anyerror = null,
    };

    /// Loads the page of one target once.
    fn load(self: *Runner, target: *const Target, loads: *Loads) !void {
        var scratch_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        var page = try self.browser.openPage();
        defer page.deinit();
        try page.setViewport(viewport[0], viewport[1], pixel_ratio);
        _ = try page.call(scratch, "Page.addScriptToEvaluateOnNewDocument", .{
            .source = try std.mem.concat(scratch, u8, &.{ try core.page.script(scratch, target), "\n__bench.readyAt = __bench.whenReady();" }),
        });
        try page.navigate(try self.server.url(scratch, try std.fmt.allocPrint(scratch, "/{s}-ascii/index.html", .{target.id})));
        try loads.ready.append(self.arena, try self.value(&page, scratch, f64, "__bench.readyAt"));
        try self.rest(&page, 100);
        if (try self.value(&page, scratch, ?f64, "performance.getEntriesByName('first-contentful-paint')[0]?.startTime ?? null")) |at| try loads.painted.append(self.arena, at);
    }

    /// Every target once in each round, in the order that the timed operations have.
    fn startups(self: *Runner, chosen: []const *const Target, order: []usize, samples: usize) ![]const scorecard.Startup {
        const all = try self.arena.alloc(Loads, chosen.len);
        @memset(all, .{});
        for (0..samples) |round| {
            core.plan.turns(order, round);
            for (order) |index| {
                const loads = &all[index];
                if (loads.failure == null) self.load(chosen[index], loads) catch |err| {
                    loads.failure = err;
                };
            }
        }
        const out = try self.arena.alloc(scorecard.Startup, chosen.len);
        for (out, all) |*startup, *loads| {
            if (loads.failure) |err| {
                startup.* = .{ .detail = try std.fmt.allocPrint(self.arena, "it stopped with {t}", .{err}) };
                continue;
            }
            const is_painted = loads.painted.items.len == samples;
            startup.* = .{
                .ready = .of(loads.ready.items),
                .first_contentful_paint = if (is_painted) .of(loads.painted.items) else null,
                .detail = if (is_painted) "" else "Chromium reported no first contentful paint",
            };
        }
        return out;
    }

    /// The files that a first visit asks for, each once and as staged. This is not a measurement
    /// of the network, which has headers and may send a file twice.
    fn size(self: *Runner, target: *const Target) !scorecard.Size {
        var scratch_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        self.server.clearRequests();
        var page = try self.openPage(scratch, target, .ascii);
        defer page.deinit();
        var files: std.ArrayList([]const u8) = .empty;
        var out: scorecard.Size = .{};
        next: for (try self.server.requests(scratch)) |request| {
            const path = std.mem.trimStart(u8, request.target, "/");
            if (std.mem.startsWith(u8, path, "css/") or std.mem.startsWith(u8, path, "favicon")) continue;
            for (files.items) |seen| if (std.mem.eql(u8, seen, path)) continue :next;
            const bytes = try self.sites.readFileAlloc(self.io, path, scratch, .limited(64 << 20));
            const packed_size = try gzipped(scratch, bytes);
            try files.append(self.arena, try self.arena.dupe(u8, path));
            const extension = std.fs.path.extension(path);
            if (std.mem.eql(u8, extension, ".wasm")) {
                out.wasm_bytes += bytes.len;
                out.wasm_gzip += packed_size;
            } else if (std.mem.eql(u8, extension, ".js") or std.mem.eql(u8, extension, ".mjs")) {
                out.script_bytes += bytes.len;
                out.script_gzip += packed_size;
            } else {
                out.other_bytes += bytes.len;
                out.other_gzip += packed_size;
            }
        }
        out.files = files.items;
        return out;
    }
};

fn medianOf(arena: Allocator, list: []const core.gates.Memory, comptime field: []const u8) !f64 {
    const values = try arena.alloc(f64, list.len);
    for (values, list) |*out, memory| out.* = if (@TypeOf(@field(memory, field)) == ?f64) @field(memory, field).? else @field(memory, field);
    return core.stats.Summary.of(values).?.median;
}

fn differences(a: loupe.png.Picture, b: loupe.png.Picture) usize {
    if (a.width != b.width or a.height != b.height) return std.math.maxInt(usize);
    var count: usize = 0;
    for (0..a.height) |y| for (0..a.width) |x| {
        count += @intFromBool(!std.mem.eql(u8, &a.at(x, y), &b.at(x, y)));
    };
    return count;
}

fn gzipped(arena: Allocator, bytes: []const u8) !u64 {
    const flate = std.compress.flate;
    var out: Io.Writer.Allocating = try .initCapacity(arena, bytes.len + 1024);
    const buffer = try arena.alloc(u8, 2 * flate.max_window_len);
    var compress: flate.Compress = try .init(&out.writer, buffer, .gzip, .level_9);
    try compress.writer.writeAll(bytes);
    try compress.finish();
    return out.written().len;
}

/// Whether `list`, with commas in it, has `name`. No list has everything.
fn isListed(list: ?[]const u8, name: []const u8) bool {
    var names = std.mem.splitScalar(u8, list orelse return true, ',');
    while (names.next()) |one| if (std.mem.eql(u8, one, name)) return true;
    return false;
}

fn readText(arena: Allocator, io: Io, path: []const u8) []const u8 {
    // Files of /proc say that they are empty, so this asks for all there is instead of a length.
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch return "";
    defer file.close(io);
    var reader = file.readerStreaming(io, &.{});
    const text = reader.interface.allocRemaining(arena, .limited(1 << 20)) catch return "";
    return std.mem.trim(u8, text, " \n");
}

fn loadAverage(text: []const u8) ?f64 {
    return std.fmt.parseFloat(f64, std.mem.sliceTo(text, ' ')) catch null;
}

/// How many Zig compilers run on the machine. Processes that end meanwhile do not count.
/// Null if nobody can say.
fn countCompilers(arena: Allocator, io: Io) ?f64 {
    var proc = Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true }) catch return null;
    defer proc.close(io);
    var count: f64 = 0;
    var entries = proc.iterate();
    while (entries.next(io) catch return null) |entry| {
        _ = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        const path = std.fmt.allocPrint(arena, "/proc/{s}/cmdline", .{entry.name}) catch return null;
        if (core.noise.isCompiler(readText(arena, io, path))) count += 1;
    }
    return count;
}

/// What follows `key` and a colon in one of the files of /proc.
fn procValue(text: []const u8, key: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, key)) {
        const colon = std.mem.findScalar(u8, line, ':') orelse continue;
        return std.mem.trim(u8, line[colon + 1 ..], " \t");
    };
    return "unknown";
}

fn describeHost(arena: Allocator, io: Io, note: []const u8, has_name: bool) !scorecard.Host {
    const names = std.posix.uname();
    const memory = std.mem.trimEnd(u8, procValue(readText(arena, io, "/proc/meminfo"), "MemTotal"), " kB");
    return .{
        .name = if (has_name) try arena.dupe(u8, std.mem.sliceTo(&names.nodename, 0)) else null,
        .system = try std.fmt.allocPrint(arena, "Linux {s}", .{std.mem.sliceTo(&names.release, 0)}),
        .processor = procValue(readText(arena, io, "/proc/cpuinfo"), "model name"),
        .cpus = try std.Thread.getCpuCount(),
        .memory_bytes = 1024 * (std.fmt.parseInt(u64, memory, 10) catch 0),
        .load_before = readText(arena, io, "/proc/loadavg"),
        .note = note,
    };
}

fn today(arena: Allocator, io: Io) ![]const u8 {
    const now: Io.Timestamp = .now(io, .real);
    const seconds: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@divTrunc(now.nanoseconds, std.time.ns_per_s)) };
    const day = seconds.getEpochDay().calculateYearDay();
    const month = day.calculateMonthDay();
    const time = seconds.getDaySeconds();
    return std.fmt.allocPrint(arena, "{d}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}Z", .{ day.year, month.month.numeric(), month.day_index + 1, time.getHoursIntoDay(), time.getMinutesIntoHour() });
}

fn gitCommit(arena: Allocator, io: Io) ![]const u8 {
    const head = std.process.run(arena, io, .{ .argv = &.{ "git", "rev-parse", "HEAD" } }) catch return "unknown";
    if (head.term != .exited or head.term.exited != 0) return "unknown";
    const status = std.process.run(arena, io, .{ .argv = &.{ "git", "status", "--porcelain" } }) catch return "unknown";
    return std.mem.concat(arena, u8, &.{ std.mem.trim(u8, head.stdout, "\n"), if (status.stdout.len > 0) " with changes" else "" });
}

const deviations = [_][]const u8{
    "The driver is written in Zig on top of loupe instead of Puppeteer. It clicks with real mouse events, traces upstream's categories and two more, for microtasks and calls into V8, and applies the rules of upstream's `computeResultsCPU`.",
    "For the timed operations and the starts all targets take turns, in an order that changes with each round. Upstream finishes one target before it starts the next. Memory is measured like that too, one target after the other.",
    "Selecting a row has as many samples as everything else. Upstream takes ten more.",
    "Every target shows the same labels. For Vanilla JS, SolidJS, Svelte and Dioxus, which call `Math.random`, a seeded generator takes its place before the page loads. blood-web and the Burin apps never call it: they have the same generator with the same seed in their WebAssembly, and so do not pay for calls from there to JavaScript.",
    "The page is a server's answer with cross-origin isolation, which `measureUserAgentSpecificMemory` needs. Nothing is cached.",
    "Upstream accepts a sample whose last commit came before the last script or layout. Here it is taken again, up to twice and with a longer wait, and a cell that still has one gets no ratio. Script of any kind counts for that, not only that of timers, frames and functions.",
    "Upstream takes off what a click waits for its one animation frame beyond 16 ms. Here only time in which its main thread did nothing counts as waiting. Garbage collection and tasks of the browser are not waiting.",
    "After the timed click the driver waits for 150 ms and for the page to answer three times, instead of looking for the changed row, so that nothing of its own runs in the page during the trace but those three empty questions. Each puts a mark into the trace, by which it is left out.",
    "Sizes are those of the staged files, each once, and compressed with gzip at level 9. Upstream uses Brotli.",
    "Memory is read after `HeapProfiler.collectGarbage` as `usedSize` and `embedderHeapUsedSize` of `Runtime.getHeapUsage`, and apart from that as the size of WebAssembly memories. Upstream's number, `measureUserAgentSpecificMemory`, is in the JSON as `total`.",
    "The memory gate, which is about the page heap alone, and the number of DOM nodes that are alive, are not upstream's.",
    "Only targets that do the work of upstream's table have ratios and a mean. The mean over the operations is a plain geometric mean, and is withheld when one of its ratios is too noisy or never settled. Upstream weighs the operations.",
    "\"Usable after\" is the first animation frame after the page and its scripts have loaded, the buttons are there and WebAssembly, if any, has started. Upstream reports the first paint.",
    "The canvas target is timed from `pointerup`, to which it reacts, instead of `click`.",
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    var stderr_buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &stderr_buffer);
    const log = &stderr.interface;
    const options = Options.parse((try init.minimal.args.toSlice(arena))[1..]) catch |err| {
        try log.print("{t}\n{s}", .{ err, usage });
        try log.flush();
        return 2;
    };
    if (options.help) {
        try log.writeAll(usage);
        try log.flush();
        return 0;
    }

    var host = try describeHost(arena, io, options.note, options.@"host-name");
    var sites = try Io.Dir.cwd().openDir(io, options.sites, .{});
    defer sites.close(io);
    const server: *loupe.Server = try .start(gpa, io, .{ .dir = sites, .headers = &loupe.cross_origin_isolation });
    defer server.deinit();

    // The sandbox stays on. loupe turns it off only when it is told to.
    var browser: loupe.Browser = try .launch(gpa, io, init.environ_map, .{
        .executable = options.chrome,
        .extra_args = &browser_args,
        .profile_parent = "zig-out/work/profiles",
        .timeout_ms = 120_000,
        .log = log,
    });
    defer browser.deinit();
    const version = (try browser.control.call(arena, "Browser.getVersion", struct {}{}, .none, {})).object;
    const product = version.get("product").?.string;
    if (!core.gates.isPinnedBrowser(product)) {
        try log.print("The browser is {s} instead of {s}.\n", .{ product, core.gates.browser_version });
        try log.flush();
        return 1;
    }
    var runner: Runner = .{ .gpa = gpa, .arena = arena, .io = io, .browser = &browser, .server = server, .sites = sites, .log = log };
    const versions = try std.json.parseFromSliceLeaky(std.json.Value, arena, try sites.readFileAlloc(io, "versions.json", arena, .limited(1 << 16)), .{});

    var chosen: std.ArrayList(*const Target) = .empty;
    for (&core.targets.all) |*target| if (isListed(options.targets, target.id)) try chosen.append(arena, target);
    if (chosen.items.len == 0) return error.NoSuchTarget;
    const elements = try arena.alloc(?f64, chosen.items.len);
    @memset(elements, null);

    // One group of entries for each operation, with the targets in the order of `chosen`.
    var groups: std.ArrayList([]Entry) = .empty;
    for ([_]Variant{ .ascii, .utf8 }) |variant| for (std.enums.values(Op)) |op| {
        if (options.@"no-ops" or !isListed(options.ops, @tagName(op))) continue;
        if (variant == .utf8 and std.mem.findScalar(Op, &core.plan.utf8_ops, op) == null) continue;
        const group = try arena.alloc(Entry, chosen.items.len);
        for (group, chosen.items) |*entry, target| entry.* = .{ .target = target, .op = op, .variant = variant };
        try groups.append(arena, group);
    };

    runner.say("checking {d} operations of {d} targets", .{ groups.items.len, chosen.items.len });
    for (groups.items) |group| for (group, elements) |*entry, *count| {
        if (entry.variant == .utf8) if (entry.target.no_utf8) |reason| {
            entry.fail(.not_measured, reason);
            continue;
        };
        runner.check(entry, count) catch |err| entry.fail(.failed_check, try std.fmt.allocPrint(arena, "the check stopped with {t}", .{err}));
        runner.say("  {t} {t} {s}: {s}", .{ entry.op, entry.variant, entry.target.id, if (entry.status == .measured) "ok" else entry.detail });
    };

    const order = try arena.alloc(usize, chosen.items.len);
    var loads: std.ArrayList(f64) = .empty;
    var compilers: std.ArrayList(f64) = .empty;
    const during = try arena.alloc(core.noise.Activity, groups.items.len);
    for (groups.items, during) |group, *activity| {
        const first_load = loads.items.len;
        const first_count = compilers.items.len;
        for (0..options.samples) |round| {
            core.plan.turns(order, round);
            if (loadAverage(readText(arena, io, "/proc/loadavg"))) |load| try loads.append(arena, load);
            if (countCompilers(arena, io)) |count| try compilers.append(arena, count);
            for (order) |index| {
                const entry = &group[index];
                if (entry.status != .measured) continue;
                try runner.sampleWhole(entry);
                if (entry.status != .measured) runner.say("  {t} {s}: {s}", .{ entry.op, entry.target.id, entry.detail });
            }
        }
        activity.* = .{
            .op = @tagName(group[0].op),
            .labels = @tagName(group[0].variant),
            .load = core.stats.Summary.of(try arena.dupe(f64, loads.items[first_load..])),
            .compilers = core.stats.Summary.of(try arena.dupe(f64, compilers.items[first_count..])),
        };
        for (group) |*entry| if (entry.status == .measured) {
            const copy = try arena.dupe(f64, entry.totals.items);
            const summary = core.stats.Summary.of(copy).?;
            runner.say("  {t} {t} {s}: {d:.1} ms [{d:.1}, {d:.1}]", .{ entry.op, entry.variant, entry.target.id, summary.median, summary.p25, summary.p75 });
        };
    }

    host.during = during;
    host.load = .of(loads.items);
    host.compilers = .of(compilers.items);

    const memory_samples: usize = if (options.smoke) 1 else 5;
    const startup_samples: usize = if (options.smoke) 2 else 15;
    const results = try arena.alloc(scorecard.Target, chosen.items.len);
    for (results, chosen.items, elements, 0..) |*result, target, count, index| {
        const cells = try arena.alloc(scorecard.Cell, groups.items.len);
        for (cells, groups.items) |*cell, group| {
            const entry = &group[index];
            cell.* = .{ .op = entry.op, .labels = entry.variant, .status = entry.status, .detail = entry.detail, .retaken = entry.retaken, .resettled = entry.resettled };
            // Samples from before a failure are not to be mistaken for a result.
            if (entry.status != .measured) continue;
            cell.samples = entry.totals.items;
            cell.total = .of(try arena.dupe(f64, entry.totals.items));
            cell.script_median = core.stats.Summary.of(try arena.dupe(f64, entry.scripts.items)).?.median;
            cell.unsettled = entry.unsettled;
        }
        result.* = .{
            .id = target.id,
            .name = target.name,
            .version = versions.object.get(target.id).?.string,
            .source = target.source,
            .license = target.license,
            .workload = target.workload,
            .elements_per_row = count,
            .notes = target.notes,
            .cells = cells,
        };
        if (options.ops != null) continue;
        if (runner.size(target)) |size| {
            result.size = size;
            runner.say("  size {s}: {d} bytes in {d} files, {d} gzipped", .{ target.id, size.raw(), size.files.len, size.gzip() });
        } else |err| result.size_detail = try std.fmt.allocPrint(arena, "adding it up stopped with {t}", .{err});
        if (runner.memory(target, memory_samples)) |memory| {
            result.memory = memory;
            runner.say("  memory {s}: kept {d:.0} bytes, {s}, and grew by {d:.0} of linear memory", .{ target.id, memory.retained.heap, if (memory.retained.ok) "pass" else "FAIL", memory.retained.wasm_peak_growth });
        } else |err| result.memory_detail = try std.fmt.allocPrint(arena, "it stopped with {t}", .{err});
    }
    if (options.ops == null) for (results, try runner.startups(chosen.items, order, startup_samples)) |*result, startup| {
        result.startup = startup;
    };
    host.load_after = readText(arena, io, "/proc/loadavg");

    var card: scorecard.Scorecard = .{
        .date = try today(arena, io),
        .burin_commit = options.commit orelse try gitCommit(arena, io),
        .is_smoke = options.smoke,
        .browser = .{
            .product = product,
            .revision = version.get("revision").?.string,
            .sandbox = true,
            .arguments = &browser_args,
            .rendering = "headless, drawing in software (SwiftShader)",
        },
        .host = host,
        .method = .{
            .samples = options.samples,
            .memory_samples = memory_samples,
            .startup_samples = startup_samples,
            .viewport = viewport,
            .device_pixel_ratio = pixel_ratio,
            .label_seed = core.labels.seed,
            .upstream = "warmup, CPU slowdown and timing rule of js-framework-benchmark at " ++ core.targets.upstream_commit,
            .deviations = &deviations,
        },
        .targets = results,
    };
    card.finish();
    var out = try Io.Dir.cwd().createDirPathOpen(io, options.out, .{});
    defer out.close(io);
    var json: Io.Writer.Allocating = .init(arena);
    try card.writeJson(&json.writer);
    try out.writeFile(io, .{ .sub_path = "scorecard.json", .data = json.written() });
    var markdown: Io.Writer.Allocating = .init(arena);
    try card.writeMarkdown(&markdown.writer);
    try out.writeFile(io, .{ .sub_path = "scorecard.md", .data = markdown.written() });
    runner.say("wrote {s}/scorecard.json and scorecard.md", .{options.out});
    return 0;
}
