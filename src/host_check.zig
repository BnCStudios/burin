//! Headless checks for a portable app. Drives the same `host.Surface` as a
//! window through every page at phone, tablet and desktop size, and checks
//! layout, text contrast, a real click on every control, and scroll motion.
const std = @import("std");
const ui = @import("components.zig");
const controls = @import("component_control.zig");
const hit_test = @import("hit_test.zig");
const motion = @import("motion_verifier.zig");
const split_compare = @import("split_compare.zig");
const ui_verifier = @import("ui_verifier.zig");
const viewport = @import("viewport.zig");
const Surface = @import("host.zig").Surface;

const Screen = struct { name: []const u8, width: f32, height: f32 };
const screens = [_]Screen{
    .{ .name = "phone", .width = 390, .height = 844 },
    .{ .name = "tablet", .width = 768, .height = 1024 },
    .{ .name = "desktop", .width = 1280, .height = 800 },
};

/// WCAG AA for body text. `ui_verifier` asks 3:1 of large text.
const min_contrast = 4.5;
/// WCAG 2.5.8 minimum target size.
const min_target = 24;
const scroll_step = 16;
const max_motion_frames = 512;

pub const Report = struct {
    pages: usize = 0,
    frames: usize = 0,
    clicks: usize = 0,
    motion_frames: usize = 0,
    findings: usize = 0,
};

/// Checks `Application` and prints each finding. Fails when there is any.
pub fn check(comptime Application: type, init: std.process.Init) !void {
    var buffer: [1024]u8 = undefined;
    var file: std.Io.File.Writer = .init(.stderr(), init.io, &buffer);
    const report = try verify(Application, init.gpa, &file.interface);
    try file.interface.print("[test-app] {s}: {d} pages, {d} layouts, {d} clicks, {d} motion frames, {d} findings\n", .{
        Application.app.name, report.pages, report.frames, report.clicks, report.motion_frames, report.findings,
    });
    try file.interface.flush();
    if (report.findings != 0) return error.AppCheckFailed;
}

/// Like `check`, but returns the counts and writes findings to `out`.
pub fn verify(comptime Application: type, gpa: std.mem.Allocator, out: *std.Io.Writer) !Report {
    try ui.validate(Application.app);
    const Session = ui.Session(Application);
    const session = try gpa.create(Session);
    defer gpa.destroy(session);
    session.* = .{};
    const surface = try Surface.create(gpa, session);
    defer surface.destroy();
    var checker: Checker = .{ .gpa = gpa, .surface = surface, .out = out };
    defer checker.nodes.deinit(gpa);
    checker.report.pages = Application.app.pages.len;
    for (screens) |screen| for (0..Application.app.pages.len) |page| {
        checker.screen = screen;
        checker.page = page;
        // Hidden content gets the same checks once its disclosures are open.
        for ([_]bool{ false, true }) |open| {
            checker.mount(session);
            if (open and !try checker.openAll()) break;
            try checker.layouts();
            checker.mount(session);
            if (open) _ = try checker.openAll();
            try checker.scrolling();
        }
        var id: u32 = 0;
        while (true) {
            checker.mount(session);
            _ = try checker.openAll();
            id = checker.nextControl(id) orelse break;
            try checker.click(id);
        }
    };
    return checker.report;
}

const Checker = struct {
    gpa: std.mem.Allocator,
    surface: *Surface,
    out: *std.Io.Writer,
    screen: Screen = screens[0],
    page: usize = 0,
    report: Report = .{},
    nodes: std.ArrayList(motion.MotionNode) = .empty,

    fn find(self: *Checker, comptime fmt: []const u8, args: anytype) !void {
        self.report.findings += 1;
        try self.out.print("[test-app] {s} {s}: " ++ fmt ++ "\n", .{ self.screen.name, self.surface.app().pages[self.page].path } ++ args);
    }

    /// Start over on the current page with the declared model and state.
    fn mount(self: *Checker, session: anytype) void {
        const surface = self.surface;
        session.reset();
        surface.state = .{ .page = self.page };
        surface.scrolls = .{};
        surface.actions = .init(1);
        surface.controller = .init(2);
        surface.input = .initSession(session, &surface.state, &surface.actions);
        surface.input.scroll_state = &surface.scrolls;
        surface.input.command_state = &surface.controller.commands;
    }

    fn draw(self: *Checker) !void {
        const vp: viewport.ViewportMetrics = try .desktop(self.screen.width, self.screen.height, 1);
        try self.surface.draw(vp);
    }

    /// Opens every identified disclosure. False when none was closed.
    fn openAll(self: *Checker) !bool {
        try self.draw();
        const surface = self.surface;
        var opened = false;
        var id: u32 = 0;
        while (self.nextControl(id)) |next| : (id = next) {
            if (surface.state.disclosureOpen(surface.app(), next) != false) continue;
            _ = try surface.state.activate(surface.app(), next);
            opened = true;
        }
        surface.state.focus = 0;
        try self.draw();
        return opened;
    }

    /// The control after `id` in Tab order, or null after the last.
    fn nextControl(self: *Checker, id: u32) ?u32 {
        const surface = self.surface;
        const before = surface.state.focus;
        defer surface.state.focus = before;
        surface.state.focus = id;
        _ = surface.input.desktop(.{ .tab_key = .{ .shift = false } }) catch return null;
        const next = surface.state.focus;
        if (next == 0 or next == id) return null;
        if (id == 0) return next;
        surface.state.focus = 0;
        _ = surface.input.desktop(.{ .tab_key = .{ .shift = false } }) catch return null;
        return if (surface.state.focus == next) null else next;
    }

    /// Check every screenful of the page.
    fn layouts(self: *Checker) !void {
        const surface = self.surface;
        while (true) {
            try self.draw();
            self.report.frames += 1;
            try self.layout();
            const root = surface.scrolls.root;
            if (root.offset >= root.max_offset) return;
            if (!surface.scrolls.scrollBy(0, @max(64, self.screen.height - 64))) return;
        }
    }

    fn layout(self: *Checker) !void {
        const surface = self.surface;
        const instances = surface.builder.slice();
        if (surface.actions.truncated or surface.actions.dropped_count != 0) try self.find("layout: too many controls on one screen", .{});
        for (instances, 0..) |*inst, i| if (!inst.isValid()) return self.find("layout: instance {d} is invalid", .{i});
        for (surface.actions.slice(), 0..) |*item, i| {
            const r = item.rect;
            if (item.label_len == 0) try self.find("layout: control {d} has no label", .{item.action_id});
            if (r[0] < 0 or r[1] < 0 or r[0] + r[2] > self.screen.width + 0.5 or r[1] + r[3] > self.screen.height + 0.5)
                try self.find("layout: control {d} \"{s}\" leaves the screen at {any}", .{ item.action_id, item.labelSlice(), r });
            const at = item.centerLogical();
            if (item.enabled and !surface.actions.isTopmostAtPoint(i, at[0], at[1]))
                try self.find("layout: control {d} \"{s}\" is covered", .{ item.action_id, item.labelSlice() });
        }
        const report = ui_verifier.verifyInstances(instances, self.screen.width, self.screen.height, surface.background(), min_contrast);
        if (report.ok()) return;
        self.report.findings += report.totalViolations();
        try self.out.print("[test-app] {s} {s}: ", .{ self.screen.name, surface.app().pages[self.page].path });
        try report.writeSummaryText(self.out);
        try self.out.writeAll("\n");
    }

    /// Bring one control into view as Tab does, then press it at its center.
    fn click(self: *Checker, id: u32) !void {
        const surface = self.surface;
        const app = surface.app();
        surface.state.focus = id;
        try self.draw();
        surface.state.focus = 0;
        try self.draw();
        self.report.clicks += 1;
        const item = surface.actions.findById(id) orelse return self.find("click: control {d} cannot be scrolled into view", .{id});
        const rect = item.rect;
        if (rect[2] < min_target or rect[3] < min_target)
            try self.find("click: control {d} \"{s}\" is only {d:.0} by {d:.0}", .{ id, item.labelSlice(), rect[2], rect[3] });
        if (!item.enabled) return;
        const at = item.centerLogical();
        const hit = hit_test.hitTestInstances(surface.builder.slice(), at[0], at[1]);
        if (hit == null or hit.?.node_id != id) return self.find("click: control {d} \"{s}\" does not receive its pointer", .{ id, item.labelSlice() });

        const width = surface.state.viewport_width;
        const node = for (app.navigation) |link| {
            if (link.id == id) break ui.Node{ .link = link };
        } else for ([_][]const ui.Node{ app.pages[self.page].children, app.panel }) |nodes| {
            if (controls.find(nodes, id, null, width, null)) |control| break control.node;
        } else return self.find("click: control {d} is not on the page", .{id});
        const value = surface.state.fieldValue(node);
        const was_open = surface.state.disclosureOpen(app, id);
        _ = try surface.dispatch(.{ .pointer_down = .{ .x = at[0], .y = at[1], .button = 0 } });
        const effect = surface.dispatch(.{ .pointer_up = .{ .x = at[0], .y = at[1], .button = 0 } }) catch |err| {
            // An empty required field answers a submission.
            if (node == .submit and err == error.Required) return;
            return self.find("click: control {d} failed with {t}", .{ id, err });
        };
        const answered = switch (node) {
            .link => |link| if (link.external) effect == .external else effect == .navigate and surface.state.page == ui.pageFor(app, link.path),
            .embed => effect == .external,
            .textarea, .input => surface.state.focus == id,
            .checkbox => !std.mem.eql(u8, value, surface.state.fieldValue(node)) or surface.state.edited(id) != null,
            .select => |select| select.options.len < 2 or surface.state.edited(id) != null,
            .disclosure => surface.state.disclosureOpen(app, id) != was_open,
            .palette_button => surface.controller.mode(app) != 0,
            .split_compare => surface.state.splitAt(app, id) == split_compare.percentAt(rect, at[0]),
            // Either a form effect or a model that accepted the submission.
            .submit => true,
            else => false,
        };
        if (!answered) try self.find("click: control {d} \"{s}\" did nothing", .{ id, item.labelSlice() });
    }

    fn record(self: *Checker, ends: *std.ArrayList(usize)) !void {
        try self.draw();
        for (self.surface.actions.slice()) |*item| try self.nodes.append(self.gpa, .{
            .node_id = item.action_id,
            .x = item.rect[0],
            .y = item.rect[1],
            .width = item.rect[2],
            .height = item.rect[3],
        });
        try ends.append(self.gpa, self.nodes.items.len);
    }

    /// An idle page must hold still, and scrolling must move every control
    /// smoothly instead of making it jump, flash or appear from nowhere.
    fn scrolling(self: *Checker) !void {
        const surface = self.surface;
        self.nodes.clearRetainingCapacity();
        var ends: std.ArrayList(usize) = .empty;
        defer ends.deinit(self.gpa);
        try self.record(&ends);
        const first = try self.gpa.dupe(u8, std.mem.sliceAsBytes(surface.builder.slice()));
        defer self.gpa.free(first);
        try self.record(&ends);
        if (!std.mem.eql(u8, first, std.mem.sliceAsBytes(surface.builder.slice()))) try self.find("motion: an idle page changes between frames", .{});
        while (ends.items.len < max_motion_frames and surface.scrolls.scrollBy(0, scroll_step)) try self.record(&ends);
        self.report.motion_frames += ends.items.len;

        const frames = try self.gpa.alloc([]const motion.MotionNode, ends.items.len);
        defer self.gpa.free(frames);
        var start: usize = 0;
        for (frames, ends.items) |*frame, end| {
            frame.* = self.nodes.items[start..end];
            start = end;
        }
        var findings: [8]motion.NodeMotionFinding = undefined;
        const report = try motion.verifyNodeMotion(frames, &.{}, .{}, &findings);
        if (report.total_findings == 0) return;
        self.report.findings += @intCast(report.total_findings);
        try self.out.print("[test-app] {s} {s}: ", .{ self.screen.name, surface.app().pages[self.page].path });
        try report.writeSummaryText(self.out);
        try self.out.writeAll("\n");
    }
};

const Good = struct {
    pub const app: ui.App = .{ .name = "Good", .navigation = &.{
        .{ .id = 1, .label = "Home", .path = "/" },
        .{ .id = 2, .label = "More", .path = "/more.html" },
    }, .pages = &.{
        .{ .path = "/", .title = "Home", .children = &.{
            .{ .disclosure = .{ .id = 3, .summary = "Details", .children = &.{.{ .link = .{ .id = 4, .label = "Inside", .path = "/more.html" } }} } },
            .{ .split_compare = .{
                .id = 5,
                .label = "Compare",
                .before = .{ .label = "A", .content = &.{.{ .card = &.{ .{ .title = "First" }, .{ .text = "The first version of a longer line of text." } } }} },
                .after = .{ .label = "B", .content = &.{.{ .card = &.{ .{ .title = "Second" }, .{ .text = "Another version of that longer line of text." } } }} },
            } },
            .{ .form = .{ .action = "/save", .children = &.{
                .{ .input = .{ .id = 6, .name = "title", .label = "Title", .required = true } },
                .{ .checkbox = .{ .id = 7, .name = "done", .label = "Done" } },
                .{ .select = .{ .id = 8, .name = "size", .label = "Size", .options = &.{ .{ .value = "s", .label = "Small" }, .{ .value = "l", .label = "Large" } } } },
                .{ .submit = .{ .id = 9, .label = "Save", .name = "save", .value = "yes" } },
            } } },
        } },
        .{ .path = "/more.html", .title = "More", .children = &(@as([1]ui.Node, .{.{ .heading = "More" }}) ++ @as([30]ui.Node, @splat(.{ .text = "Line" })) ++
            @as([1]ui.Node, .{.{ .link = .{ .id = 10, .label = "Docs", .path = "https://example.com", .external = true } }})) },
    } };
};

test "a sound app passes with every control clicked at every size" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const report = try verify(Good, std.testing.allocator, &out.writer);
    try std.testing.expectEqualStrings("", out.written());
    try std.testing.expectEqual(0, report.findings);
    try std.testing.expectEqual(2, report.pages);
    // Nine controls on the first page, and both links and the site link on the second.
    try std.testing.expectEqual(screens.len * (9 + 3), report.clicks);
    try std.testing.expect(report.motion_frames > 40);
}

test "unreadable text is a finding on every screen" {
    const Faint = struct {
        pub const app: ui.App = .{ .name = "Faint", .tokens = .{ .ink = 0xe8e6e0ff }, .pages = &.{
            .{ .path = "/", .title = "Faint", .children = &.{.{ .text = "Pale" }} },
        } };
    };
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const report = try verify(Faint, std.testing.allocator, &out.writer);
    try std.testing.expectEqual(screens.len * 4, report.findings);
    try std.testing.expectEqual(screens.len, std.mem.count(u8, out.written(), "[test-app]"));
    try std.testing.expect(std.mem.find(u8, out.written(), "[test-app] phone /: VerifyReport") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "contrast") != null);
}
