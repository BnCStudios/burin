//! How long an action took, from the events that Chromium traced.
//!
//! This is what js-framework-benchmark does (`computeResultsCPU` in `webdriver-ts/src/timeline.ts`
//! at the pinned commit): from the start of the input event to the end of the commit that follows
//! the last script, timer, animation frame or layout. It includes style, layout, paint and the
//! commit, but not what the compositor and the GPU process do after that.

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
    rendering,
    /// Any other event of the page. Its handlers, if there are any, are function calls.
    dispatch,
};

pub const Event = struct {
    kind: Kind,
    /// Microseconds.
    start: f64,
    end: f64,
    pid: i64,

    /// Null for events that do not matter here.
    pub fn parse(value: Value) ?Event {
        const object = switch (value) {
            .object => |o| o,
            else => return null,
        };
        const name = string(object.get("name")) orelse return null;
        const start = number(object.get("ts")) orelse return null;
        const pid: i64 = @trunc(number(object.get("pid")) orelse return null);
        const is_complete = if (string(object.get("ph"))) |phase| std.mem.eql(u8, phase, "X") else false;
        const kind: Kind = if (std.mem.eql(u8, name, "EventDispatch"))
            std.meta.stringToEnum(Kind, eventType(object) orelse return null) orelse .dispatch
        else if (std.mem.eql(u8, name, "RequestAnimationFrame"))
            .animation_request
        else if (!is_complete or isFromDriver(name, object))
            return null
        else
            names.get(name) orelse return null;
        const duration = if (kind == .animation_request) 0 else number(object.get("dur")) orelse 0;
        return .{ .kind = kind, .start = start, .end = start + duration, .pid = pid };
    }

    const names: std.StaticStringMap(Kind) = .initComptime(.{
        .{ "Layout", .layout },
        .{ "FunctionCall", .function_call },
        .{ "Commit", .commit },
        .{ "FireAnimationFrame", .animation_frame },
        .{ "TimerFire", .timer },
        .{ "RunMicrotasks", .script },
        .{ "EvaluateScript", .script },
        .{ "v8.evaluateModule", .script },
        .{ "FireIdleCallback", .script },
        .{ "V8.Execute", .script },
        .{ "UpdateLayoutTree", .rendering },
        .{ "PrePaint", .rendering },
        .{ "Paint", .rendering },
        .{ "Layerize", .rendering },
    });

    fn isScript(self: Event) bool {
        return switch (self.kind) {
            .layout, .commit, .animation_request, .rendering => false,
            else => true,
        };
    }
};

/// Each question of the driver runs as a script that, unlike those of the page, comes without data
/// about its source. It is not work of the page, and would keep every page from being done.
fn isFromDriver(name: []const u8, object: std.json.ObjectMap) bool {
    if (!std.mem.eql(u8, name, "EvaluateScript")) return false;
    const args = object.get("args") orelse return false;
    return args == .object and args.object.get("data") == null;
}

fn eventType(object: std.json.ObjectMap) ?[]const u8 {
    var found: Value = .{ .object = object };
    for ([_][]const u8{ "args", "data", "type" }) |key| found = switch (found) {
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

/// Sorts the events.
pub fn measure(events: []Event, rule: Rule) Error!Timing {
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
            var last = first;
            for (events) |event| if (event.pid == first.pid and event.start > first.end) switch (event.kind) {
                .animation_frame, .timer, .layout, .function_call, .script => last = event,
                else => {},
            };
            var fallback: ?Event = null;
            for (events) |event| if (event.pid == first.pid and event.kind == .commit and event.start > first.end) {
                if (event.start > last.end) break :blk event;
                fallback = event;
            };
            is_settled = false;
            break :blk fallback orelse return error.NoCommit;
        },
        .next_frame => blk: {
            const frame = for (events) |event| {
                if (event.pid == first.pid and event.kind == .animation_frame and event.start > first.end) break event;
            } else return error.NoFrame;
            for (events) |event| if (event.pid == first.pid and event.kind == .commit and event.start > frame.end) break :blk event;
            return error.NoCommit;
        },
    };
    var total = commit.end - first.start;
    if (rule == .until_quiet) total -= idleBeforeFrame(events, first, commit);
    return .{ .total = total / 1000, .script = scriptBetween(events, first, commit.end) / 1000, .is_settled = is_settled };
}

/// An action that waits for one animation frame can wait for longer than a frame takes when the
/// browser was idle. Upstream takes off what is over 16 ms. This counts only the time in which the
/// trace has nothing of the page at all, because a page that works until the frame is not idle.
fn idleBeforeFrame(events: []const Event, input: Event, commit: Event) f64 {
    var requests: usize = 0;
    var frames: usize = 0;
    var frame: Event = undefined;
    for (events) |event| {
        if (event.pid != input.pid) continue;
        if (event.kind == .animation_request and event.start >= input.start and event.start <= input.end) requests += 1;
        if (event.kind == .animation_frame and event.start >= input.start and event.start < commit.start) {
            if (frames == 0) frame = event;
            frames += 1;
        }
    }
    if (requests != 1 or frames != 1 or frame.start <= input.end) return 0;
    for (events) |event| if (event.pid == input.pid and event.kind == .layout and event.start > input.end and event.start < frame.start) return 0;
    const idle = frame.start - input.end - covered(events, input.pid, input.end, frame.start, isAnything);
    return @max(0, idle - 16_000);
}

fn isAnything(_: Event) bool {
    return true;
}

fn scriptBetween(events: []const Event, input: Event, end: f64) f64 {
    return covered(events, input.pid, input.start, end, Event.isScript);
}

/// How much of the time between `start` and `end` has an event that `counts`. Events that lie in
/// each other count once. The events are sorted by their end.
fn covered(events: []const Event, pid: i64, start: f64, end: f64, counts: fn (Event) bool) f64 {
    var total: f64 = 0;
    // Backwards, everything after `from` is counted.
    var from = end;
    var i = events.len;
    while (i > 0) {
        i -= 1;
        const event = events[i];
        if (event.pid != pid or !counts(event)) continue;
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
    return .{ .kind = kind, .start = start * 1000, .end = end * 1000, .pid = 7 };
}

test "from the click to the end of the commit after the last layout" {
    var events = [_]Event{
        at(.mousedown, 90, 91),                                           at(.commit, 92, 93),   at(.click, 100, 110),  at(.function_call, 101, 109),
        at(.commit, 111, 112),                                            at(.layout, 113, 120), at(.commit, 125, 128), at(.commit, 200, 201),
        .{ .kind = .commit, .start = 121_000, .end = 122_000, .pid = 8 },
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
    for ([_]Kind{ .timer, .script, .rendering, .dispatch, .commit }) |kind| {
        // Only 2 of the 28 ms before the frame have nothing in them.
        var busy = [_]Event{ click, request, at(kind, 3, 29) } ++ rest;
        try testing.expectApproxEqAbs(35, (try measure(&busy, .until_quiet)).total, 1e-9);
    }
    // 18 of the 28 ms are idle, 2 more than a frame takes.
    var half = [_]Event{ click, request, at(.timer, 3, 13) } ++ rest;
    try testing.expectApproxEqAbs(33, (try measure(&half, .until_quiet)).total, 1e-9);
    // Another process does not make this one busy.
    var other = [_]Event{ click, request, at(.timer, 3, 29) } ++ rest;
    other[2].pid = 8;
    try testing.expectApproxEqAbs(23, (try measure(&other, .until_quiet)).total, 1e-9);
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
        .{ .kind = .click, .start = 0, .end = 1000, .pid = 1 },
        .{ .kind = .commit, .start = 2000, .end = 3000, .pid = 1 },
    };
    try testing.expectApproxEqAbs(3, (try measure(&events, .until_quiet)).total, 1e-9);
}

test "events are read from the protocol" {
    const text =
        \\[{"name":"EventDispatch","ph":"X","ts":1000,"dur":50,"pid":3,"args":{"data":{"type":"click"}}},
        \\{"name":"EventDispatch","ph":"X","ts":1000,"dur":50,"pid":3,"args":{"data":{"type":"focus"}}},
        \\{"name":"Commit","ph":"X","ts":2000.5,"dur":10,"pid":3,"args":{}},
        \\{"name":"Commit","ph":"B","ts":2000,"pid":3},
        \\{"name":"RequestAnimationFrame","ph":"I","ts":5,"pid":3,"args":{}},
        \\{"name":"EvaluateScript","ph":"X","ts":1,"dur":1,"pid":3,"args":{"data":{"url":"http://a/b.js"}}},
        \\{"name":"EvaluateScript","ph":"X","ts":1,"dur":1,"pid":3,"args":{}},
        \\{"name":"Other","ph":"X","ts":2000,"dur":10,"pid":3}, 7, {"name":"Commit","ph":"X","ts":"x","pid":3}]
    ;
    var parsed = try std.json.parseFromSlice(Value, testing.allocator, text, .{});
    defer parsed.deinit();
    const want = [_]?Event{
        .{ .kind = .click, .start = 1000, .end = 1050, .pid = 3 },
        .{ .kind = .dispatch, .start = 1000, .end = 1050, .pid = 3 },
        .{ .kind = .commit, .start = 2000.5, .end = 2010.5, .pid = 3 },
        null,
        .{ .kind = .animation_request, .start = 5, .end = 5, .pid = 3 },
        .{ .kind = .script, .start = 1, .end = 2, .pid = 3 },
        null,
        null,
        null,
        null,
    };
    for (want, parsed.value.array.items) |event, value| try testing.expectEqualDeep(event, Event.parse(value));
}
