//! Compare two plates by wiping between them. Any noninteractive component can
//! be a plate, so images, text and whole designs compare the same way.
//!
//! Canvas hosts drag the wipe, or move it with Left and Right. Web pages use a
//! native radio group over the plates, so clicks and arrow keys work without
//! scripts, and the browser owns the position. Native widget hosts have no
//! overlapping views and list both plates.
const std = @import("std");
const ui = @import("components.zig");

/// Percent between two stops of the arrow keys and of the web control.
pub const step = 5;
pub const stops = 100 / step + 1;

pub const Plate = struct {
    label: []const u8,
    /// Drawn over the full width of the comparison. Links, fields and other
    /// controls are rejected, as are scrolling and slides.
    content: []const ui.Node,
};

pub const SplitCompare = struct {
    id: u32,
    label: []const u8,
    /// Shows left of the wipe.
    before: Plate,
    /// Shows right of the wipe.
    after: Plate,
    /// Initial wipe in percent from the left.
    position: u8 = 50,

    /// Both plates in reading order.
    pub fn plates(self: SplitCompare) [2]Plate {
        return .{ self.before, self.after };
    }

    /// Text is checked by `ui.validate`, which also walks both plates.
    pub fn check(self: SplitCompare) error{ InvalidPosition, InteractivePlate }!void {
        if (self.position > 100) return error.InvalidPosition;
        for (self.plates()) |plate| try checkStatic(plate.content);
    }
};

fn checkStatic(nodes: []const ui.Node) error{InteractivePlate}!void {
    for (nodes) |raw| {
        var node = raw;
        while (node == .styled) : (node = node.styled.child.*) {
            const layout = node.styled.layout orelse continue;
            if (layout.scroll or layout.slides != null) return error.InteractivePlate;
        }
        switch (node) {
            .heading, .title, .text, .caption, .badge, .divider, .image, .figure => {},
            .card, .column, .row, .list, .list_row => |group| try checkStatic(group),
            else => return error.InteractivePlate,
        }
    }
}

/// Whether a validated tree has a comparison outside its plates.
pub fn uses(nodes: []const ui.Node) bool {
    for (nodes) |raw| switch (raw.viewportContent(null).?) {
        .split_compare => return true,
        .card, .column, .row, .list, .list_row => |group| if (uses(group)) return true,
        inline .fragment, .form, .disclosure => |group| if (uses(group.children)) return true,
        else => {},
    };
    return false;
}

/// Wipe position under a pointer at `x`, for a comparison drawn in `rect`.
pub fn percentAt(rect: [4]f32, x: f32) u8 {
    if (!(rect[2] > 0) or !std.math.isFinite(x)) return 0;
    return @intFromFloat(@round(std.math.clamp((x - rect[0]) / rect[2], 0, 1) * 100));
}

/// The next stop in either direction.
pub fn nudge(position: u8, right: bool) u8 {
    if (right) return @min(100, (position / step + 1) * step);
    return ((position + step - 1) / step -| 1) * step;
}

/// The web stop closest to `position`.
pub fn nearestStop(position: u8) u8 {
    return (position + step / 2) / step * step;
}

/// Rules shared by every comparison on a site.
pub fn writeStyles(out: *std.Io.Writer, accent: u32) std.Io.Writer.Error!void {
    const wipe = ".burin [data-burin-wipe]";
    try out.writeAll(wipe ++ "{display:grid;position:relative;overflow:hidden;min-height:44px}" ++
        wipe ++ ">div{grid-area:1/1;min-width:0}" ++
        wipe ++ ">div:nth-of-type(1){clip-path:inset(0 calc(100% - var(--burin-wipe)) 0 0)}" ++
        wipe ++ ">div:nth-of-type(2){clip-path:inset(0 0 0 var(--burin-wipe))}");
    try out.print(wipe ++ ">span{{position:absolute;inset-block:0;left:calc(var(--burin-wipe) - 1px);width:2px;background:#{x:0>8};pointer-events:none}}", .{accent});
    try out.writeAll(wipe ++ ">input:focus-visible~span{outline:var(--burin-focus-ring,3px solid CanvasText)}" ++
        // Invisible radios tile the plates. Each covers the pixels nearest to its stop.
        wipe ++ ">input{appearance:none;position:absolute;inset-block:0;z-index:1;height:100%;min-height:0;margin:0;padding:0;border:0;opacity:0;cursor:ew-resize}");
    try out.writeAll(".burin [data-burin-wipe-labels]{justify-content:space-between}");
    for (0..stops) |i| {
        const at = i * step;
        const left = @as(f32, @floatFromInt(at)) - @as(f32, step) / 2;
        try out.print(wipe ++ ">input[value=\"{d}\"]{{left:{d}%;width:{d}%}}" ++
            wipe ++ ">input[value=\"{d}\"]:checked~*{{--burin-wipe:{d}%}}", .{ at, left, step, at, at });
    }
}

test "positions follow the pointer, the arrow keys and the web stops" {
    const rect: [4]f32 = .{ 100, 0, 200, 80 };
    for ([_]struct { f32, u8 }{ .{ 0, 0 }, .{ 100, 0 }, .{ 101, 1 }, .{ 200, 50 }, .{ 300, 100 }, .{ 900, 100 }, .{ std.math.nan(f32), 0 } }) |c|
        try std.testing.expectEqual(c[1], percentAt(rect, c[0]));
    try std.testing.expectEqual(0, percentAt(@splat(0), 4));
    for ([_][3]u8{ .{ 0, 0, 5 }, .{ 3, 0, 5 }, .{ 50, 45, 55 }, .{ 52, 50, 55 }, .{ 98, 95, 100 }, .{ 100, 95, 100 } }) |c| {
        try std.testing.expectEqual(c[1], nudge(c[0], false));
        try std.testing.expectEqual(c[2], nudge(c[0], true));
    }
    for ([_][2]u8{ .{ 0, 0 }, .{ 2, 0 }, .{ 3, 5 }, .{ 50, 50 }, .{ 98, 100 }, .{ 100, 100 } }) |c|
        try std.testing.expectEqual(c[1], nearestStop(c[0]));
}

const example: ui.App = .{ .name = "Compare", .pages = &.{.{ .path = "/", .title = "Compare", .children = &.{
    .{ .link = .{ .id = 1, .label = "Home", .path = "/" } },
    .{ .split_compare = .{
        .id = 7,
        .label = "Poster <A/B>",
        .position = 32,
        .before = .{ .label = "Draft", .content = &.{ui.styled(.{ .background = 0xf4d8c8ff, .padding = 20 }, .{ .card = &.{.{ .title = "Quiet draft" }} })} },
        .after = .{ .label = "Final", .content = &.{ui.styled(.{ .background = 0xc8e4f4ff, .padding = 20 }, .{ .card = &.{ .{ .title = "Loud final" }, .{ .text = "One more line" } } })} },
    } },
    .{ .text = "Below" },
} }} };

test "plates reject controls, scrolling, repeated IDs and positions past the edge" {
    try ui.validate(example);
    const plate: Plate = .{ .label = "A", .content = &.{.{ .text = "a" }} };
    const Case = struct { SplitCompare, anyerror };
    const scroll = ui.arrange(.{ .scroll = true }, .{ .column = &.{} });
    const link: ui.Node = .{ .link = .{ .id = 9, .label = "Go", .path = "/" } };
    inline for ([_]Case{
        .{ .{ .id = 7, .label = "x", .before = plate, .after = .{ .label = "B", .content = &.{.{ .card = &.{link} }} } }, error.InteractivePlate },
        .{ .{ .id = 7, .label = "x", .before = .{ .label = "B", .content = &.{scroll} }, .after = plate }, error.InteractivePlate },
        .{ .{ .id = 7, .label = "x", .before = plate, .after = plate, .position = 101 }, error.InvalidPosition },
        .{ .{ .id = 0, .label = "x", .before = plate, .after = plate }, error.InvalidId },
        .{ .{ .id = 7, .label = " ", .before = plate, .after = plate }, error.EmptyName },
        .{ .{ .id = 7, .label = "x", .before = .{ .label = "", .content = &.{} }, .after = plate }, error.EmptyName },
    }) |case| {
        const app: ui.App = .{ .name = "x", .pages = &.{.{ .path = "/", .title = "x", .children = &.{.{ .split_compare = case[0] }} }} };
        try std.testing.expectError(case[1], ui.validate(app));
    }
    const node = example.pages[0].children[1];
    const twice: ui.App = .{ .name = "x", .pages = &.{.{ .path = "/", .title = "x", .children = &.{ node, node } }} };
    try std.testing.expectError(error.InvalidId, ui.validate(twice));
}

test "the page works without scripts and starts at the nearest stop" {
    var buffer: [65536]u8 = undefined;
    var out = std.Io.Writer.fixed(&buffer);
    var state: ui.State = .{};
    _ = try ui.web.viewWithState(example, "/", &out, &state);
    for ([_][]const u8{
        "role=\"radiogroup\" aria-label=\"Poster &lt;A/B&gt;\"",
        // No form owner, so the wipe never joins a submission.
        "<input type=\"radio\" form=\"\" name=\"burin-split-7\" value=\"30\" aria-label=\"30% Draft\" checked>",
        "Quiet draft",
        "<small>Final</small>",
    }) |part| try std.testing.expect(std.mem.find(u8, out.buffered(), part) != null);
    try std.testing.expectEqual(stops, std.mem.count(u8, out.buffered(), "<input"));
    try std.testing.expectEqual(1, std.mem.count(u8, out.buffered(), " checked"));

    try state.setSplit(example, 7, 80);
    out = .fixed(&buffer);
    _ = try ui.web.viewWithState(example, "/", &out, &state);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "value=\"80\" aria-label=\"80% Draft\" checked>") != null);

    out = .fixed(&buffer);
    try ui.web.stylesheet(example, &out);
    try std.testing.expectEqual(1, std.mem.count(u8, out.buffered(), "input[value=\"30\"]:checked~*{--burin-wipe:30%}"));
    // Styles inside the plates keep the numbering that the markup uses.
    try std.testing.expect(std.mem.find(u8, out.buffered(), "data-burin-style=\"0-2\"") != null);
    out = .fixed(&buffer);
    try ui.web.stylesheet(.{ .name = "x", .pages = &.{.{ .path = "/", .title = "x", .children = &.{} }} }, &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "data-burin-wipe") == null);
}

test "a drawn wipe clips both plates and follows drags, taps and keys" {
    const kit = @import("kit.zig");
    const alloc = std.testing.allocator;
    const Canvas = struct {
        glyphs: @import("atlas.zig").GlyphAtlas,
        instances: [2048]@import("instance.zig").Instance,
        actions: @import("a11y.zig").ActionSurface,
        state: ui.State,
        scrolls: ui.draw.ScrollState,
        input: ui.input.Input,

        fn draw(self: *@This()) ![]const @import("instance.zig").Instance {
            var builder = kit.DrawBuilder.init(&self.instances, &@import("theme.zig").LIGHT, &self.glyphs);
            _ = try ui.draw.drawWithScroll(example, &self.state, try .desktop(640, 480, 1), &builder, &self.actions, &self.scrolls);
            return builder.slice();
        }
        /// Right edge of the first plate and left edge of the second.
        fn edges(instances: []const @import("instance.zig").Instance) [2]f32 {
            var found: [2]f32 = @splat(-1);
            for (instances) |*inst| {
                if (inst.fill_rgba[0] == @as(f32, 0xf4) / 255) found[0] = inst.clip_rect[0] + inst.clip_rect[2];
                if (inst.fill_rgba[0] == @as(f32, 0xc8) / 255) found[1] = inst.clip_rect[0];
            }
            return found;
        }
    };
    const canvas = try alloc.create(Canvas);
    defer alloc.destroy(canvas);
    canvas.glyphs.initInPlace();
    canvas.actions = .init(1);
    canvas.state = .{};
    canvas.scrolls = .{};
    canvas.input = .{ .app = example, .state = &canvas.state, .surface = &canvas.actions, .scroll_state = &canvas.scrolls };

    var at = Canvas.edges(try canvas.draw());
    const rect = canvas.actions.findById(7).?.rect;
    try std.testing.expectEqualStrings("Poster <A/B>: 32%", canvas.actions.findById(7).?.labelSlice());
    for (at) |edge| try std.testing.expectApproxEqAbs(rect[0] + rect[2] * 0.32, edge, 0.01);

    // A press moves the wipe at once and a drag past the edge stops there.
    const y = rect[1] + 10;
    _ = try canvas.input.desktop(.{ .pointer_down = .{ .x = rect[0] + rect[2] * 0.6, .y = y, .button = 0 } });
    try std.testing.expectEqual(60, canvas.state.splitAt(example, 7).?);
    _ = try canvas.input.desktop(.{ .pointer_move = .{ .x = rect[0] + rect[2] * 0.25, .y = y + 300 } });
    at = Canvas.edges(try canvas.draw());
    for (at) |edge| try std.testing.expectApproxEqAbs(rect[0] + rect[2] * 0.25, edge, 0.01);
    _ = try canvas.input.desktop(.{ .pointer_move = .{ .x = -50, .y = y } });
    try std.testing.expectEqual(0, canvas.state.splitAt(example, 7).?);
    _ = try canvas.draw();
    _ = try canvas.input.desktop(.{ .pointer_up = .{ .x = 5000, .y = y, .button = 0 } });
    try std.testing.expectEqual(100, canvas.state.splitAt(example, 7).?);
    _ = try canvas.input.desktop(.{ .pointer_move = .{ .x = rect[0], .y = y } });
    try std.testing.expectEqual(100, canvas.state.splitAt(example, 7).?);

    // Focus stays on the comparison, so the arrow keys continue from there.
    _ = try canvas.draw();
    try std.testing.expectEqual(7, canvas.actions.focused_action_id);
    _ = try canvas.input.desktop(.{ .key_chord = .{ .mods = 0, .key = .arrow_left } });
    try std.testing.expectEqual(95, canvas.state.splitAt(example, 7).?);
    _ = try canvas.input.desktop(.{ .key_chord = .{ .mods = 0, .key = .home } });
    _ = try canvas.input.desktop(.{ .key_chord = .{ .mods = 0, .key = .arrow_right } });
    try std.testing.expectEqual(5, canvas.state.splitAt(example, 7).?);
    for ([_]u8{ 50, 100, 0 }) |want| {
        _ = try canvas.input.activateFocused();
        try std.testing.expectEqual(want, canvas.state.splitAt(example, 7).?);
        _ = try canvas.draw();
    }

    // Touch wipes only once a contact moves sideways, so pages still scroll.
    const mobile = @import("mobile.zig");
    var device: mobile.MobileState = .{};
    const down: mobile.TouchPoint = .{ .touch_id = 3, .logical_x = rect[0] + rect[2] / 2, .logical_y = y };
    var move = down;
    move.phase = @backingInt(mobile.TouchPhase.moved);
    _ = try canvas.input.touch(&device, down);
    move.logical_y += 20;
    _ = try canvas.input.touch(&device, move);
    move.logical_x = rect[0] + rect[2] * 0.9;
    _ = try canvas.input.touch(&device, move);
    move.phase = @backingInt(mobile.TouchPhase.ended);
    _ = try canvas.input.touch(&device, move);
    try std.testing.expectEqual(0, canvas.state.splitAt(example, 7).?);
    _ = try canvas.input.touch(&device, down);
    move = down;
    move.phase = @backingInt(mobile.TouchPhase.moved);
    move.logical_x = rect[0] + rect[2] * 0.7;
    _ = try canvas.input.touch(&device, move);
    try std.testing.expectEqual(70, canvas.state.splitAt(example, 7).?);
    move.phase = @backingInt(mobile.TouchPhase.ended);
    _ = try canvas.input.touch(&device, move);
    // A tap jumps straight to the finger.
    move = down;
    move.logical_x = rect[0] + rect[2] * 0.2;
    _ = try canvas.input.touch(&device, move);
    move.phase = @backingInt(mobile.TouchPhase.ended);
    _ = try canvas.input.touch(&device, move);
    try std.testing.expectEqual(20, canvas.state.splitAt(example, 7).?);
}
