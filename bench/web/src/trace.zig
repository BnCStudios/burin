//! How long an action took, from the events that Chromium traced.
//!
//! This is what js-framework-benchmark does (`computeResultsCPU` in `webdriver-ts/src/timeline.ts`
//! at the pinned commit): from the start of the input event to the end of the commit that follows
//! the last script, timer, animation frame or layout. It includes style, layout, paint and the
//! commit, but not what the compositor and the GPU process do after that.
//!
//! The names and the categories they need are in Chromium's and V8's sources. `driver.zig` lists them.

const std = @import("std");
const Value = std.json.Value;

pub const Kind = enum {
    click,
    pointerup,
    mousedown,
    layout,
    function_call,
    commit,
    animation_frame,
    timer,
    animation_request,
    script,
    /// A script that was evaluated, by the page or for a question of the driver.
    evaluation,
    /// Any other event of the page. Its handlers, if there are any, are function calls.
    dispatch,
    /// Anything else that a thread was busy with, such as a task, a paint or a collection of
    /// garbage. It is neither script nor a reason to wait for another commit.
    busy,
    /// Says that the evaluation around it is a question of the driver.
    probe_mark,
    /// Only the driver made the page do this.
    driver,
};

/// `probe` has the page put this into the trace.
const probe_label = "burin-bench-probe";

/// An expression for the driver to ask in the page during a trace. The evaluation of any other
/// expression counts as work of the page.
pub fn probe(comptime expression: []const u8) []const u8 {
    return "(console.timeStamp('" ++ probe_label ++ "'), " ++ expression ++ ")";
}

pub const Event = struct {
    kind: Kind,
    /// Microseconds.
    start: f64,
    end: f64,
    pid: i64,
    tid: i64,

    /// Null for events that do not matter here.
    pub fn parse(value: Value) ?Event {
        const object = switch (value) {
            .object => |o| o,
            else => return null,
        };
        // `performance.mark` lets a page put any name into the trace.
        if (std.mem.indexOf(u8, string(object.get("cat")) orelse "", "blink.user_timing") != null) return null;
        const name = string(object.get("name")) orelse return null;
        const start = number(object.get("ts")) orelse return null;
        const pid: i64 = @trunc(number(object.get("pid")) orelse return null);
        const tid: i64 = @trunc(number(object.get("tid")) orelse return null);
        // What takes less than a microsecond comes as an instant event.
        const phase = string(object.get("ph")) orelse return null;
        const is_instant = std.mem.eql(u8, phase, "I");
        const kind: Kind = if (std.mem.eql(u8, name, "RequestAnimationFrame"))
            .animation_request
        else if (std.mem.eql(u8, name, "TimeStamp"))
            if (std.mem.eql(u8, inData(object, "message") orelse return null, probe_label)) .probe_mark else return null
        else if (!is_instant and !std.mem.eql(u8, phase, "X"))
            return null
        else if (std.mem.eql(u8, name, "EventDispatch"))
            inputs.get(inData(object, "type") orelse "") orelse .dispatch
        else
            names.get(name) orelse if (is_instant) return null else .busy;
        const duration = switch (kind) {
            .animation_request, .probe_mark => 0,
            else => number(object.get("dur")) orelse 0,
        };
        return .{ .kind = kind, .start = start, .end = start + duration, .pid = pid, .tid = tid };
    }

    /// The only events of the page that count for themselves. Pages can give their own any name.
    const inputs: std.StaticStringMap(Kind) = .initComptime(.{
        .{ "click", .click },
        .{ "pointerup", .pointerup },
        .{ "mousedown", .mousedown },
    });

    const names: std.StaticStringMap(Kind) = .initComptime(.{
        .{ "Layout", .layout },
        .{ "FunctionCall", .function_call },
        .{ "Commit", .commit },
        .{ "FireAnimationFrame", .animation_frame },
        .{ "TimerFire", .timer },
        .{ "RunMicrotasks", .script },
        .{ "EvaluateScript", .evaluation },
        .{ "v8.evaluateModule", .script },
        .{ "FireIdleCallback", .script },
        .{ "V8.Execute", .script },
    });

    fn isScript(self: Event) bool {
        return switch (self.kind) {
            .click, .pointerup, .mousedown, .function_call, .animation_frame, .timer, .script, .evaluation, .dispatch => true,
            .layout, .commit, .animation_request, .busy, .probe_mark, .driver => false,
        };
    }

    fn isAnything(self: Event) bool {
        return self.kind != .driver;
    }

    fn isOnSameThread(self: Event, other: Event) bool {
        return self.pid == other.pid and self.tid == other.tid;
    }

    fn holds(self: Event, other: Event) bool {
        return self.isOnSameThread(other) and self.start <= other.start and self.end >= other.end;
    }
};

fn inData(object: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    var found: Value = .{ .object = object };
    for ([_][]const u8{ "args", "data", name }) |key| found = switch (found) {
        .object => |o| o.get(key) orelse return null,
        else => return null,
    };
    return string(found);
}

fn string(value: ?Value) ?[]const u8 {
    return switch (value orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// A number of the protocol, or null for anything else.
pub fn number(value: ?Value) ?f64 {
    return switch (value orelse return null) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

/// Whether the browser says, with `Tracing.tracingComplete`, that it dropped nothing. What is left
/// of a trace could end too early and make a page look fast. No answer counts as a loss.
pub fn isWhole(params: ?Value) bool {
    const object = switch (params orelse return false) {
        .object => |o| o,
        else => return false,
    };
    return switch (object.get("dataLossOccurred") orelse return false) {
        .bool => |lost| !lost,
        else => false,
    };
}

pub const Rule = enum {
    /// As upstream does it, for pages that go quiet after the action.
    until_quiet,
    /// For a page that draws in every animation frame, which never goes quiet: until the commit
    /// of the first animation frame after the event, which is the one that shows its effect.
    next_frame,
};

pub const Timing = struct {
    /// Milliseconds.
    total: f64,
    /// Of `total`, the time in which some script ran.
    script: f64,
    /// Whether the commit came after everything else, as it should. Otherwise it is only the last
    /// one there was, and `total` leaves out work that came later. Upstream accepts that. Here such
    /// a sample is taken again, and a cell that has one gets no ratio.
    is_settled: bool = true,
};

pub const Error = error{ NotOneInput, NoFrame, NoCommit };

/// Takes the questions of the driver out of the work of the page: each evaluation around a mark, all
/// that ran in it, and the task that ran nothing else. What has a kind of its own in that task stays.
fn leaveOutProbes(events: []Event) void {
    for (0..events.len) |i| {
        const mark = events[i];
        if (mark.kind != .probe_mark) continue;
        var around: ?Event = null;
        for (events) |event| if (event.kind == .evaluation and event.holds(mark)) {
            if (around == null or around.?.holds(event)) around = event;
        };
        const question = around orelse continue;
        for (events) |*event| {
            if (question.holds(event.*) or (event.kind == .busy and event.holds(question))) event.kind = .driver;
        }
    }
}

/// Sorts the events, and looks only at the thread that had the input. That is the main thread of the
/// page, on which Chromium records its commits too (`ProxyMain::BeginMainFrame`).
pub fn measure(events: []Event, rule: Rule) Error!Timing {
    leaveOutProbes(events);
    std.mem.sort(Event, events, {}, struct {
        fn before(_: void, a: Event, b: Event) bool {
            return a.end < b.end;
        }
    }.before);
    const input_kind: Kind = if (rule == .until_quiet) .click else .pointerup;
    var input: ?Event = null;
    var presses: usize = 0;
    for (events) |event| {
        if (event.kind == .mousedown) presses += 1;
        if (event.kind != input_kind) continue;
        if (input != null) return error.NotOneInput;
        input = event;
    }
    if (presses > 1) return error.NotOneInput;
    const first = input orelse return error.NotOneInput;

    var is_settled = true;
    const commit = switch (rule) {
        .until_quiet => blk: {
            // Tasks of a thread come one after the other or lie in each other, so what ends last is
            // what the page did last.
            var done = first.end;
            for (events) |event| if (event.isOnSameThread(first) and event.end > first.end) switch (event.kind) {
                .animation_frame, .timer, .layout, .function_call, .script, .evaluation => done = event.end,
                else => {},
            };
            var fallback: ?Event = null;
            for (events) |event| if (event.isOnSameThread(first) and event.kind == .commit and event.start >= first.end) {
                if (event.end >= done) break :blk event;
                fallback = event;
            };
            is_settled = false;
            break :blk fallback orelse return error.NoCommit;
        },
        .next_frame => blk: {
            const frame = for (events) |event| {
                if (event.isOnSameThread(first) and event.kind == .animation_frame and event.start >= first.end) break event;
            } else return error.NoFrame;
            for (events) |event| if (event.isOnSameThread(first) and event.kind == .commit and event.start >= frame.end) break :blk event;
            return error.NoCommit;
        },
    };
    var total = commit.end - first.start;
    if (rule == .until_quiet) total -= idleBeforeFrame(events, first, commit);
    return .{ .total = total / 1000, .script = scriptBetween(events, first, commit.end) / 1000, .is_settled = is_settled };
}

/// An action that waits for one animation frame can wait for longer than a frame takes when the
/// browser was idle. Upstream takes off what is over 16 ms. This counts only the time in which the
/// thread did nothing at all, or nothing but answer the driver.
fn idleBeforeFrame(events: []const Event, input: Event, commit: Event) f64 {
    var requests: usize = 0;
    var frames: usize = 0;
    var frame: Event = undefined;
    for (events) |event| {
        if (!event.isOnSameThread(input)) continue;
        if (event.kind == .animation_request and event.start >= input.start and event.start <= input.end) requests += 1;
        if (event.kind == .animation_frame and event.start >= input.start and event.start < commit.start) {
            if (frames == 0) frame = event;
            frames += 1;
        }
    }
    if (requests != 1 or frames != 1 or frame.start <= input.end) return 0;
    for (events) |event| if (event.isOnSameThread(input) and event.kind == .layout and event.start > input.end and event.start < frame.start) return 0;
    const idle = frame.start - input.end - covered(events, input, input.end, frame.start, Event.isAnything);
    return @max(0, idle - 16_000);
}

fn scriptBetween(events: []const Event, input: Event, end: f64) f64 {
    return covered(events, input, input.start, end, Event.isScript);
}

/// How much of the time between `start` and `end` has an event that `counts`, on the thread of
/// `input`. Events that lie in each other count once. The events are sorted by their end.
fn covered(events: []const Event, input: Event, start: f64, end: f64, counts: fn (Event) bool) f64 {
    var total: f64 = 0;
    // Backwards, everything after `from` is counted.
    var from = end;
    var i = events.len;
    while (i > 0) {
        i -= 1;
        const event = events[i];
        if (!event.isOnSameThread(input) or !counts(event)) continue;
        const a = @max(event.start, start);
        const b = @min(event.end, from);
        if (b <= a) continue;
        total += b - a;
        from = a;
    }
    return total;
}

const testing = std.testing;

fn at(kind: Kind, start: f64, end: f64) Event {
    return .{ .kind = kind, .start = start * 1000, .end = end * 1000, .pid = 7, .tid = 1 };
}

/// Measures events as the browser sends them. They are on thread 1 of process 7 unless they say
/// otherwise, and last from `ts` to `ts + dur` in milliseconds.
fn measureText(comptime text: []const u8) !Timing {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var events: std.ArrayList(Event) = .empty;
    for (try std.json.parseFromSliceLeaky([]Value, arena, "[" ++ text ++ "]", .{})) |*value| {
        for ([_][]const u8{ "ts", "dur" }) |key| if (number(value.object.get(key))) |ms| try value.object.put(arena, key, .{ .float = 1000 * ms });
        for ([_][]const u8{ "pid", "tid" }, [_]i64{ 7, 1 }) |key, usual| if (value.object.get(key) == null) try value.object.put(arena, key, .{ .integer = usual });
        if (Event.parse(value.*)) |event| try events.append(arena, event);
    }
    return measure(events.items, .until_quiet);
}

test "from the click to the end of the commit after the last layout" {
    var events = [_]Event{
        at(.mousedown, 90, 91),                                                     at(.commit, 92, 93),   at(.click, 100, 110),  at(.function_call, 101, 109),
        at(.commit, 111, 112),                                                      at(.layout, 113, 120), at(.commit, 125, 128), at(.commit, 200, 201),
        .{ .kind = .commit, .start = 121_000, .end = 122_000, .pid = 8, .tid = 1 },
    };
    const timing = try measure(&events, .until_quiet);
    try testing.expectApproxEqAbs(28, timing.total, 1e-9);
    try testing.expectApproxEqAbs(10, timing.script, 1e-9);
}

test "script in several tasks is added up, and script in script is not" {
    var events = [_]Event{ at(.click, 0, 2), at(.script, 3, 6), at(.function_call, 4, 5), at(.timer, 7, 8), at(.layout, 9, 10), at(.commit, 11, 12) };
    const timing = try measure(&events, .until_quiet);
    try testing.expectApproxEqAbs(12, timing.total, 1e-9);
    try testing.expectApproxEqAbs(6, timing.script, 1e-9);
}

test "without a commit after the last event the last one counts, and without any it is an error" {
    var events = [_]Event{ at(.click, 0, 2), at(.commit, 3, 4), at(.timer, 9, 10) };
    const timing = try measure(&events, .until_quiet);
    try testing.expectApproxEqAbs(4, timing.total, 1e-9);
    try testing.expect(!timing.is_settled);
    try testing.expectError(error.NoCommit, measure(events[0..1], .until_quiet));
}

test "script after the last commit leaves a sample unsettled" {
    var events = [_]Event{ at(.click, 0, 2), at(.layout, 3, 4), at(.commit, 5, 6), at(.script, 9, 10), at(.commit, 12, 13) };
    // The commit after the script settles it, and counts.
    const settled = try measure(&events, .until_quiet);
    try testing.expect(settled.is_settled);
    try testing.expectApproxEqAbs(13, settled.total, 1e-9);
    const early = try measure(events[0..4], .until_quiet);
    try testing.expect(!early.is_settled);
    try testing.expectApproxEqAbs(6, early.total, 1e-9);
    // The browser tells the page that something else is under the pointer, and nobody listens.
    events[3].kind = .dispatch;
    try testing.expect((try measure(events[0..4], .until_quiet)).is_settled);
}

test "one input, no more and no less" {
    var twice = [_]Event{ at(.click, 0, 2), at(.click, 3, 4), at(.commit, 5, 6) };
    try testing.expectError(error.NotOneInput, measure(&twice, .until_quiet));
    var presses = [_]Event{ at(.mousedown, 0, 1), at(.mousedown, 1, 2), at(.click, 3, 4), at(.commit, 5, 6) };
    try testing.expectError(error.NotOneInput, measure(&presses, .until_quiet));
    try testing.expectError(error.NotOneInput, measure(&.{}, .until_quiet));
}

test "waiting for an idle animation frame is not held against a page" {
    var events = [_]Event{ at(.click, 0, 2), at(.animation_request, 1, 1), at(.animation_frame, 30, 31), at(.layout, 32, 33), at(.commit, 34, 35) };
    // The frame came 28 ms after the click, 12 more than one takes.
    try testing.expectApproxEqAbs(23, (try measure(&events, .until_quiet)).total, 1e-9);
    for (&events) |*event| if (event.kind == .animation_request) {
        event.kind = .script;
    };
    try testing.expectApproxEqAbs(35, (try measure(&events, .until_quiet)).total, 1e-9);
}

test "a page that works until the frame was not idle" {
    const click = at(.click, 0, 2);
    const request = at(.animation_request, 1, 1);
    const rest = [_]Event{ at(.animation_frame, 30, 31), at(.layout, 32, 33), at(.commit, 34, 35) };
    for ([_]Kind{ .timer, .script, .evaluation, .busy, .dispatch, .commit }) |kind| {
        // Only 2 of the 28 ms before the frame have nothing in them.
        var busy = [_]Event{ click, request, at(kind, 3, 29) } ++ rest;
        try testing.expectApproxEqAbs(35, (try measure(&busy, .until_quiet)).total, 1e-9);
    }
    // 18 of the 28 ms are idle, 2 more than a frame takes.
    var half = [_]Event{ click, request, at(.timer, 3, 13) } ++ rest;
    try testing.expectApproxEqAbs(33, (try measure(&half, .until_quiet)).total, 1e-9);
    // Another process or thread does not make this one busy.
    for ([_][2]i64{ .{ 8, 1 }, .{ 7, 2 } }) |place| {
        var other = [_]Event{ click, request, at(.timer, 3, 29) } ++ rest;
        other[2].pid, other[2].tid = place;
        try testing.expectApproxEqAbs(23, (try measure(&other, .until_quiet)).total, 1e-9);
    }
}

test "a collection of garbage before the frame is not idle time" {
    const timing = try measureText(
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"RequestAnimationFrame","ph":"I","ts":1,"args":{"data":{"id":1}}},
        \\{"name":"MajorGC","ph":"X","ts":3,"dur":26,"args":{"type":"allocation limit"}},
        \\{"name":"FireAnimationFrame","ph":"X","ts":30,"dur":1,"args":{"data":{"id":1}}},
        \\{"name":"Layout","ph":"X","ts":32,"dur":1,"args":{}},
        \\{"name":"Commit","ph":"X","ts":34,"dur":1,"args":{}}
    );
    try testing.expectApproxEqAbs(35, timing.total, 1e-9);
    try testing.expect(timing.is_settled);
    // It is not script either.
    try testing.expectApproxEqAbs(3, timing.script, 1e-9);
}

test "an event of the page that is named commit does not end the measurement" {
    const timing = try measureText(
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"EventDispatch","ph":"X","ts":3,"dur":1,"args":{"data":{"type":"commit"}}},
        \\{"name":"Commit","ph":"X","ts":10,"dur":1,"args":{}}
    );
    try testing.expectApproxEqAbs(11, timing.total, 1e-9);
    try testing.expectApproxEqAbs(3, timing.script, 1e-9);
}

test "a mark of the page has no meaning, whatever its name" {
    const timing = try measureText(
        \\{"name":"EventDispatch","cat":"devtools.timeline","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"Commit","cat":"blink.user_timing","ph":"I","ts":3,"args":{}},
        \\{"name":"RequestAnimationFrame","cat":"blink.user_timing","ph":"I","ts":4,"args":{"data":{"id":1}}},
        \\{"name":"Commit","cat":"disabled-by-default-devtools.timeline","ph":"X","ts":10,"dur":1,"args":{}},
        \\{"name":"TimerFire","cat":"blink.user_timing","ph":"I","ts":12,"args":{}}
    );
    try testing.expectApproxEqAbs(11, timing.total, 1e-9);
    try testing.expectApproxEqAbs(2, timing.script, 1e-9);
    try testing.expect(timing.is_settled);
}

test "a commit settles nothing while script still runs, or on another thread" {
    const start =
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"FunctionCall","ph":"X","ts":2,"dur":10,"args":{"data":{}}},
        \\{"name":"Commit","ph":"X","ts":3,"dur":1,"tid":2,"args":{}}
    ;
    try testing.expectError(error.NoCommit, measureText(start));
    const settled = try measureText(start ++
        \\,{"name":"Commit","ph":"X","ts":12,"dur":1,"args":{}}
    );
    try testing.expectApproxEqAbs(13, settled.total, 1e-9);
    try testing.expect(settled.is_settled);
    // On one thread, script that began before the commit and ends after it.
    const around = try measureText(
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"FunctionCall","ph":"X","ts":2,"dur":10,"args":{"data":{}}},
        \\{"name":"Commit","ph":"X","ts":3,"dur":1,"args":{}}
    );
    try testing.expect(!around.is_settled);
}

test "script that does not say whose it is belongs to the page" {
    const start =
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"Commit","ph":"X","ts":3,"dur":1,"args":{}}
    ;
    for ([_]Timing{
        try measureText(start ++
            \\,{"name":"EvaluateScript","ph":"X","ts":5,"dur":20,"args":{}}
        ),
        try measureText(start ++
            \\,{"name":"RunMicrotasks","ph":"X","ts":5,"dur":20,"args":{"microtask_count":1}}
        ),
        try measureText(start ++
            \\,{"name":"V8.Execute","ph":"X","ts":5,"dur":20,"args":{}}
        ),
        // The mark of another label, on another thread, or next to the evaluation.
        try measureText(start ++
            \\,{"name":"EvaluateScript","ph":"X","ts":5,"dur":20,"args":{}},
            \\{"name":"TimeStamp","ph":"I","ts":6,"args":{"data":{"message":"mine"}}},
            \\{"name":"TimeStamp","ph":"I","ts":6,"tid":2,"args":{"data":{"message":"burin-bench-probe"}}},
            \\{"name":"TimeStamp","ph":"I","ts":26,"args":{"data":{"message":"burin-bench-probe"}}}
        ),
    }) |timing| {
        try testing.expectApproxEqAbs(4, timing.total, 1e-9);
        try testing.expect(!timing.is_settled);
    }
    const asked = try measureText(start ++
        \\,{"name":"EvaluateScript","ph":"X","ts":5,"dur":20,"args":{}},
        \\{"name":"TimeStamp","ph":"I","ts":6,"args":{"data":{"message":"burin-bench-probe"}}},
        \\{"name":"V8.Execute","ph":"X","ts":7,"dur":2,"args":{}}
    );
    try testing.expect(asked.is_settled);
    try testing.expect(std.mem.find(u8, probe("0"), "'burin-bench-probe'") != null);
}

test "a question of the driver is neither work nor a reason to wait" {
    const page =
        \\{"name":"EventDispatch","ph":"X","ts":0,"dur":2,"args":{"data":{"type":"click"}}},
        \\{"name":"RequestAnimationFrame","ph":"I","ts":1,"args":{"data":{"id":1}}},
        \\{"name":"FireAnimationFrame","ph":"X","ts":30,"dur":1,"args":{"data":{"id":1}}},
        \\{"name":"Layout","ph":"X","ts":32,"dur":1,"args":{}},
        \\{"name":"Commit","ph":"X","ts":34,"dur":1,"args":{}},
        \\{"name":"RunTask","ph":"X","ts":5,"dur":20,"args":{}},
        \\{"name":"EvaluateScript","ph":"X","ts":6,"dur":18,"args":{}}
    ;
    // Without a mark it is work, so 8 of the 28 ms before the frame are idle.
    try testing.expectApproxEqAbs(35, (try measureText(page)).total, 1e-9);
    const mark =
        \\,{"name":"TimeStamp","ph":"I","ts":7,"args":{"data":{"message":"burin-bench-probe"}}}
    ;
    const asked = try measureText(page ++ mark);
    try testing.expectApproxEqAbs(23, asked.total, 1e-9);
    try testing.expectApproxEqAbs(3, asked.script, 1e-9);
    // The page's own work in the same task stays.
    const both = try measureText(page ++ mark ++
        \\,{"name":"MinorGC","ph":"X","ts":5,"dur":1,"args":{}},
        \\{"name":"TimerFire","ph":"X","ts":24,"dur":1,"args":{}}
    );
    try testing.expectApproxEqAbs(25, both.total, 1e-9);
    try testing.expectApproxEqAbs(4, both.script, 1e-9);
}

test "script never takes longer than all of it" {
    var random_state: std.Random.DefaultPrng = .init(1);
    const random = random_state.random();
    var settled: usize = 0;
    for (0..20_000) |_| {
        var events: [12]Event = undefined;
        events[0] = at(.click, 0, 2);
        events[1] = at(.animation_request, 1, 1);
        for (events[2..], 0..) |*event, i| {
            const start = 40 * random.float(f64);
            const kind: Kind = if (i == 0) .animation_frame else if (i == 1) .commit else random.enumValue(Kind);
            event.* = at(if (kind == .click or kind == .mousedown) .timer else kind, start, start + 15 * random.float(f64));
            if (i > 1) event.tid = random.intRangeAtMost(i64, 1, 2);
        }
        const timing = measure(&events, .until_quiet) catch continue;
        settled += @intFromBool(timing.is_settled);
        try testing.expect(timing.script >= 0);
        try testing.expect(timing.script <= timing.total + 1e-9);
    }
    try testing.expect(settled > 100);
}

test "a page that always draws is done with its first frame after the event" {
    var events = [_]Event{
        at(.animation_frame, 0, 1),   at(.commit, 2, 3),   at(.pointerup, 10, 14),       at(.commit, 15, 16), at(.click, 16.1, 16.2),
        at(.animation_frame, 17, 20), at(.commit, 21, 22), at(.animation_frame, 33, 34), at(.commit, 35, 36),
    };
    const timing = try measure(&events, .next_frame);
    try testing.expectApproxEqAbs(12, timing.total, 1e-9);
    try testing.expectApproxEqAbs(7.1, timing.script, 1e-9);
    try testing.expectError(error.NoFrame, measure(events[0..5], .next_frame));
}

test "a trace with a loss is not whole, though it can be measured" {
    const text =
        \\[{"dataLossOccurred":false}, {"dataLossOccurred":true}, {}, {"dataLossOccurred":"false"}, 7]
    ;
    var parsed = try std.json.parseFromSlice([]Value, testing.allocator, text, .{});
    defer parsed.deinit();
    for (parsed.value, 0..) |params, i| try testing.expectEqual(i == 0, isWhole(params));
    try testing.expect(!isWhole(null));
    // The layout and its commit after this one are gone, and nothing in the events shows it.
    var events = [_]Event{
        .{ .kind = .click, .start = 0, .end = 1000, .pid = 1, .tid = 1 },
        .{ .kind = .commit, .start = 2000, .end = 3000, .pid = 1, .tid = 1 },
    };
    try testing.expectApproxEqAbs(3, (try measure(&events, .until_quiet)).total, 1e-9);
}

test "events are read from the protocol" {
    const text =
        \\[{"name":"EventDispatch","ph":"X","ts":1000,"dur":50,"pid":3,"tid":4,"args":{"data":{"type":"click"}}},
        \\{"name":"EventDispatch","ph":"X","ts":1000,"dur":50,"pid":3,"tid":4,"args":{"data":{"type":"focus"}}},
        \\{"name":"EventDispatch","ph":"X","ts":1000,"dur":50,"pid":3,"tid":4,"args":{}},
        \\{"name":"Commit","ph":"X","ts":2000.5,"dur":10,"pid":3,"tid":4,"args":{}},
        \\{"name":"RequestAnimationFrame","ph":"I","ts":5,"pid":3,"tid":4,"args":{}},
        \\{"name":"EvaluateScript","ph":"X","ts":1,"dur":1,"pid":3,"tid":4,"args":{"data":{"url":"http://a/b.js"}}},
        \\{"name":"RunMicrotasks","ph":"X","ts":1,"dur":1,"pid":3,"tid":4},
        \\{"name":"Other","ph":"X","ts":1,"dur":1,"pid":3,"tid":4},
        \\{"name":"TimeStamp","ph":"I","ts":5,"pid":3,"tid":4,"args":{"data":{"message":"burin-bench-probe"}}},
        \\{"name":"TimeStamp","ph":"I","ts":5,"pid":3,"tid":4,"args":{"data":{"message":"other"}}},
        \\{"name":"EventDispatch","ph":"I","ts":5,"pid":3,"tid":4,"args":{"data":{"type":"pointerup"}}}, {"name":"Other","ph":"I","ts":5,"pid":3,"tid":4},
        \\{"name":"Commit","ph":"B","ts":2000,"pid":3,"tid":4}, {"name":"Commit","ph":"X","ts":2000,"dur":10,"pid":3},
        \\7, {"name":"Commit","ph":"X","ts":"x","pid":3,"tid":4}]
    ;
    var parsed = try std.json.parseFromSlice(Value, testing.allocator, text, .{});
    defer parsed.deinit();
    const Want = struct { Kind, f64, f64 };
    const want = [_]?Want{
        .{ .click, 1000, 1050 }, .{ .dispatch, 1000, 1050 }, .{ .dispatch, 1000, 1050 }, .{ .commit, 2000.5, 2010.5 }, .{ .animation_request, 5, 5 },
        .{ .evaluation, 1, 2 },  .{ .script, 1, 2 },         .{ .busy, 1, 2 },           .{ .probe_mark, 5, 5 },       null,
        .{ .pointerup, 5, 5 },   null,                       null,                       null,                         null,
        null,
    };
    try testing.expectEqual(want.len, parsed.value.array.items.len);
    for (want, parsed.value.array.items) |one, value| {
        const event: ?Event = if (one) |w| .{ .kind = w[0], .start = w[1], .end = w[2], .pid = 3, .tid = 4 } else null;
        try testing.expectEqualDeep(event, Event.parse(value));
    }
    // What a page calls its events says nothing about what they are.
    for (std.meta.fieldNames(Kind)) |name| {
        const json = try std.fmt.allocPrint(testing.allocator, "{{\"name\":\"EventDispatch\",\"ph\":\"X\",\"ts\":1,\"dur\":1,\"pid\":3,\"tid\":4,\"args\":{{\"data\":{{\"type\":\"{s}\"}}}}}}", .{name});
        defer testing.allocator.free(json);
        var own = try std.json.parseFromSlice(Value, testing.allocator, json, .{});
        defer own.deinit();
        const is_input = std.mem.eql(u8, name, "click") or std.mem.eql(u8, name, "pointerup") or std.mem.eql(u8, name, "mousedown");
        if (!is_input) try testing.expectEqual(Kind.dispatch, Event.parse(own.value).?.kind);
    }
}
