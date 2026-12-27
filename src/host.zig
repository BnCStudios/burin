//! Runs a portable `ui.App` in a desktop window with no other code:
//!
//!     pub fn main(init: std.process.Init) !void {
//!         try burin.host.run(@import("app.zig"), init, .{});
//!     }
//!
//! `Surface` is the platform-independent part. It takes `shell.DesktopEvent`
//! and `keymap.KeyCode`, draws with the CPU rasterizer and answers with
//! `shell.DesktopAction`. Each backend only moves events and pixels, and
//! `check` drives the same surface without a window.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("components.zig");
const a11y = @import("a11y.zig");
const atlas = @import("atlas.zig");
const cpu = @import("cpu_raster.zig");
const images = @import("image_atlas.zig");
const instance = @import("instance.zig");
const keymap = @import("keymap.zig");
const kit = @import("kit.zig");
const platform = @import("platform.zig");
const png = @import("host_png.zig");
const shell = @import("shell.zig");
const theme = @import("theme.zig");
const viewport = @import("viewport.zig");

pub const check = @import("host_check.zig").check;

/// Whether `run` can open a window on the target.
pub const supported = switch (builtin.os.tag) {
    .windows, .linux, .macos => true,
    else => false,
};
const backend = switch (builtin.os.tag) {
    .windows => @import("host_win32.zig"),
    .linux => @import("host_x11.zig"),
    .macos => @import("host_macos.zig"),
    else => struct {},
};

pub const Options = struct {
    /// Initial size of the content in logical units.
    width: u16 = 1120,
    height: u16 = 760,
    /// Directory that serves the app's root-relative image and font paths.
    /// Images must be PNG and fonts static TrueType. An image that cannot be
    /// loaded shows its description.
    assets: ?[]const u8 = null,
    /// Receives links and form posts that leave the app. By default HTTPS
    /// links open in the browser and posts are logged, as no server runs here.
    on_effect: ?*const fn (ui.Effect) void = null,
};

/// What a backend needs to open its window.
pub const Window = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    title: []const u8,
    width: u16,
    height: u16,
};

/// Opens a window for `Application`, which exports `app` and optionally
/// `Interaction` like any component app. Returns once the window closes.
pub fn run(comptime Application: type, init: std.process.Init, options: Options) !void {
    if (!supported) @compileError("burin.host.run opens windows on Windows, Linux and macOS");
    try ui.validate(Application.app);
    const session = try init.gpa.create(ui.Session(Application));
    defer init.gpa.destroy(session);
    session.* = .{};
    const surface = try Surface.create(init.gpa, session);
    defer surface.destroy();
    surface.on_effect = options.on_effect;
    if (options.assets) |root| {
        var dir = try std.Io.Dir.cwd().openDir(init.io, root, .{});
        defer dir.close(init.io);
        try surface.loadAssets(init.io, dir);
    }
    try backend.run(surface, .{
        .io = init.io,
        .gpa = init.gpa,
        .title = surface.title(),
        .width = options.width,
        .height = options.height,
    });
    if (surface.fault) |err| return err;
}

const max_instances = 16384;
const max_actions = 8;
/// One press of Up or Down, in logical units.
const line_scroll = 48;

/// One mounted app, its input and its last frame. Coordinates in events are
/// logical. Not thread safe.
pub const Surface = struct {
    gpa: std.mem.Allocator,
    idiom: platform.PlatformIdiom = .nativeTarget(),
    state: ui.State,
    actions: a11y.ActionSurface,
    controller: ui.command_draw.Controller,
    scrolls: ui.draw.ScrollState,
    input: ui.input.Input,
    glyphs: atlas.GlyphAtlas,
    pictures: images.ImageAtlas,
    image_assets: []ui.draw.ImageAsset = &.{},
    font_assets: []ui.draw.FontAsset = &.{},
    instances: [max_instances]instance.Instance,
    builder: kit.DrawBuilder,
    pixels: []u8 = &.{},
    size: [2]u32 = .{ 0, 0 },
    scale: f32 = 1,
    /// The last frame no longer matches the app.
    dirty: bool = true,
    /// First error that stopped drawing. The backend closes the window.
    fault: ?anyerror = null,
    on_effect: ?*const fn (ui.Effect) void = null,
    cursor: platform.CursorShape = .arrow,
    pending: [max_actions]shell.DesktopAction = undefined,
    pending_count: usize = 0,
    clipboard: [ui.max_value_bytes]u8 = undefined,
    /// HTTPS link waiting for the backend. See `takeUrl`.
    url: [ui.max_target_bytes]u8 = undefined,
    url_len: usize = 0,

    /// `session` is a pointer to a `ui.Session` that outlives the surface.
    pub fn create(gpa: std.mem.Allocator, session: anytype) !*Surface {
        const self = try gpa.create(Surface);
        self.* = .{
            .gpa = gpa,
            .state = .{},
            .actions = .init(1),
            .controller = .init(2),
            .scrolls = .{},
            .input = undefined,
            .glyphs = undefined,
            .pictures = undefined,
            .instances = undefined,
            .builder = undefined,
        };
        self.glyphs.initInPlace();
        self.pictures.reset();
        self.builder = .init(&self.instances, &theme.LIGHT, &self.glyphs);
        self.input = .initSession(session, &self.state, &self.actions);
        self.input.scroll_state = &self.scrolls;
        self.input.command_state = &self.controller.commands;
        return self;
    }

    pub fn destroy(self: *Surface) void {
        const gpa = self.gpa;
        gpa.free(self.pixels);
        gpa.free(self.image_assets);
        gpa.free(self.font_assets);
        gpa.destroy(self);
    }

    pub fn app(self: *const Surface) ui.App {
        return self.input.app;
    }

    pub fn title(self: *const Surface) []const u8 {
        return self.app().name;
    }

    /// Reads the images and fonts that the app declares. Call before the first frame.
    pub fn loadAssets(self: *Surface, io: std.Io, dir: std.Io.Dir) !void {
        const fonts = try self.gpa.alloc(ui.draw.FontAsset, self.app().font_faces.len);
        errdefer self.gpa.free(fonts);
        var count: usize = 0;
        for (self.app().font_faces) |face| {
            const bytes = readAsset(self.gpa, io, dir, face.src) catch |err| {
                report(.warn, "font {s} is not available: {t}", .{ face.src, err });
                continue;
            };
            defer self.gpa.free(bytes);
            fonts[count].initInPlace(face, bytes) catch |err| {
                report(.warn, "font {s} is not a static TrueType face: {t}", .{ face.src, err });
                continue;
            };
            count += 1;
        }
        if (!self.gpa.resize(fonts, count)) {
            const kept = try self.gpa.alloc(ui.draw.FontAsset, count);
            for (kept, fonts[0..count]) |*to, *from| to.* = from.*;
            self.gpa.free(fonts);
            self.font_assets = kept;
        } else self.font_assets = fonts[0..count];

        var pictures: png.Set = .{ .gpa = self.gpa };
        defer pictures.deinit();
        for (self.app().pages) |page| try collectImages(&pictures, io, dir, page.children);
        try collectImages(&pictures, io, dir, self.app().panel);
        self.image_assets = try pictures.pack(&self.pictures);
        self.dirty = true;
    }

    fn collectImages(set: *png.Set, io: std.Io, dir: std.Io.Dir, nodes: []const ui.Node) !void {
        for (nodes) |raw| switch (raw.viewportContent(null).?) {
            .card, .column, .row, .list, .list_row => |group| try collectImages(set, io, dir, group),
            inline .fragment, .form, .disclosure => |group| try collectImages(set, io, dir, group.children),
            .split_compare => |split| for (split.plates()) |plate| try collectImages(set, io, dir, plate.content),
            .image => |image| try collectImage(set, io, dir, image),
            .figure => |figure| try collectImage(set, io, dir, figure.image),
            else => {},
        };
    }

    fn collectImage(set: *png.Set, io: std.Io, dir: std.Io.Dir, image: ui.Image) !void {
        if (set.reuse(image)) return;
        const bytes = readAsset(set.gpa, io, dir, image.src) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return report(.warn, "image {s} is not available: {t}", .{ image.src, err }),
        };
        defer set.gpa.free(bytes);
        set.add(image, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => report(.warn, "image {s} is not a supported PNG: {t}", .{ image.src, err }),
        };
    }

    fn editable(self: *const Surface) bool {
        const item = self.actions.findById(self.state.focus) orelse return false;
        return item.capabilities_mask & a11y.ActionItem.CAP_SET_VALUE != 0;
    }

    /// Deliver one normalized event. A rejected edit or submission leaves the
    /// app as it was, so backends have nothing to recover.
    pub fn event(self: *Surface, ev: shell.DesktopEvent) void {
        switch (ev) {
            .close_requested => self.emit(.close_window),
            .pointer_move => {},
            else => self.dirty = true,
        }
        const wiping = self.input.wipe != null;
        const effect = self.dispatch(ev) catch |err| return report(.debug, "{t}: {t}", .{ ev, err });
        if (wiping and ev == .pointer_move) self.dirty = true;
        self.apply(effect);
        if (ev == .pointer_move) self.updateCursor();
    }

    /// Like `event`, but hands the effect or error to the caller instead of the window.
    pub fn dispatch(self: *Surface, ev: shell.DesktopEvent) !ui.Effect {
        if (try self.controller.desktop(&self.input, ev, self.editable())) |effect| return effect;
        return self.input.desktop(ev);
    }

    /// Deliver a key press. Returns false when the key should type its text.
    /// `clipboard` is only read by the paste shortcut.
    pub fn key(self: *Surface, code: keymap.KeyCode, mods: u8, clipboard: []const u8) bool {
        return self.press(code, mods, clipboard) catch |err| {
            report(.debug, "{t}: {t}", .{ code, err });
            self.dirty = true;
            return true;
        };
    }

    fn press(self: *Surface, code: keymap.KeyCode, mods: u8, clipboard: []const u8) !bool {
        const typing = self.editable();
        // An open palette filters by text, which arrives as an event.
        if (self.controller.mode(self.app()) != 0 and mods & ~platform.MOD_SHIFT == 0 and printable(code)) return false;
        if (commandKey(code)) |byte| if (try self.controller.key(&self.input, byte, mods, typing)) |effect| {
            self.dirty = true;
            self.apply(effect);
            return true;
        };
        const shortcut = shortcutKey(code);
        if (shortcut) |known| if (self.idiom.resolveShortcut(mods, known)) |action| switch (action) {
            .copy, .cut => {
                const id = self.state.focus;
                if (!typing or self.state.isPassword(self.app(), id)) return true;
                const value = self.state.currentValue(self.app(), id);
                const n = a11y.utf8SafePrefixLen(value, self.clipboard.len);
                @memcpy(self.clipboard[0..n], value[0..n]);
                self.emit(.{ .set_clipboard = self.clipboard[0..n] });
                if (action == .cut) try self.state.edit(self.app(), id, "");
                self.dirty = true;
                return true;
            },
            .paste => {
                if (clipboard.len != 0) self.event(.{ .clipboard_paste = clipboard });
                return true;
            },
            .close_surface, .quit_app => {
                self.event(.close_requested);
                return true;
            },
            else => {},
        };
        const plain = mods & ~platform.MOD_SHIFT == 0;
        switch (code) {
            .tab => if (plain) self.event(.{ .tab_key = .{ .shift = mods != 0 } }),
            .backspace => self.event(.backspace),
            .escape => {
                self.state.focus = 0;
                self.actions.clearFocus();
                self.dirty = true;
            },
            .enter, .space => {
                if (!plain) return true;
                if (typing) {
                    if (code == .space) return false;
                    // Single-line fields reject a line break and stay as they were.
                    self.event(.{ .text_input = "\n" });
                    return true;
                }
                if (self.state.focus == 0) return true;
                self.dirty = true;
                self.apply(try self.input.activateFocused());
            },
            .arrow_left, .arrow_right => self.event(.{ .key_chord = .{ .mods = mods, .key = shortcut.? } }),
            .home, .end => if (self.state.splitAt(self.app(), self.state.focus) != null) {
                self.event(.{ .key_chord = .{ .mods = mods, .key = shortcut.? } });
            } else self.scrollBy(if (code == .home) -std.math.floatMax(f32) else std.math.floatMax(f32)),
            .arrow_up => self.scrollBy(-line_scroll),
            .arrow_down => self.scrollBy(line_scroll),
            .page_up => self.scrollBy(-self.pageScroll()),
            .page_down => self.scrollBy(self.pageScroll()),
            else => return false,
        }
        return true;
    }

    fn pageScroll(self: *const Surface) f32 {
        return @max(line_scroll, @as(f32, @floatFromInt(self.size[1])) / self.scale - line_scroll);
    }

    fn scrollBy(self: *Surface, delta: f32) void {
        if (self.scrolls.scrollBy(0, delta)) self.dirty = true;
    }

    fn apply(self: *Surface, effect: ui.Effect) void {
        switch (effect) {
            .none => return,
            .navigate => self.emit(.{ .set_title = self.title() }),
            .external, .submit => if (self.on_effect == null) switch (effect) {
                .external => |target| if (std.mem.startsWith(u8, target, "https://") and target.len <= self.url.len) {
                    @memcpy(self.url[0..target.len], target);
                    self.url_len = target.len;
                } else report(.info, "{s} needs a web server and is not part of this window", .{target}),
                .submit => |form| report(.info, "{t} {s} needs a server. Handle it with Interaction or Options.on_effect", .{ form.method, form.action }),
                else => unreachable,
            },
        }
        self.dirty = true;
        if (self.on_effect) |handler| handler(effect);
    }

    fn emit(self: *Surface, action: shell.DesktopAction) void {
        if (self.pending_count == self.pending.len) return;
        self.pending[self.pending_count] = action;
        self.pending_count += 1;
    }

    /// Actions for the window since the last call. Slices stay valid until the next event.
    pub fn drain(self: *Surface) []const shell.DesktopAction {
        defer self.pending_count = 0;
        return self.pending[0..self.pending_count];
    }

    /// HTTPS address to open in the browser, at most once per activation.
    pub fn takeUrl(self: *Surface) ?[]const u8 {
        if (self.url_len == 0) return null;
        defer self.url_len = 0;
        return self.url[0..self.url_len];
    }

    fn updateCursor(self: *Surface) void {
        const at = self.input.pointer orelse return;
        const kind = if (self.input.wipe != null) kit.CursorKind.ew_resize else self.builder.resolveCursor(at[0], at[1]);
        // Both enums share the same ordinals.
        const shape: platform.CursorShape = @fromBackingInt(@backingInt(kind));
        if (shape == self.cursor) return;
        self.cursor = shape;
        self.emit(.{ .set_cursor = shape });
    }

    /// Milliseconds until `tick` is due, or null while nothing is timed.
    pub fn wakeAfter(self: *const Surface) ?u32 {
        const left = self.controller.remainingMs(self.app());
        return if (left == 0) null else left;
    }

    /// Call with one monotonic clock whenever the window wakes.
    pub fn tick(self: *Surface, now_ms: u64) void {
        const effect = self.controller.advanceTo(&self.input, now_ms) catch return;
        if (effect) |value| {
            self.dirty = true;
            self.apply(value);
        }
    }

    /// Lay out and record the frame without rasterizing it.
    pub fn draw(self: *Surface, vp: viewport.ViewportMetrics) !void {
        try self.glyphs.setScaleFactor(vp.scale_factor);
        self.record(vp) catch |err| switch (err) {
            // Text in many sizes can fill the atlas. Keep only what this frame shows.
            error.AtlasEntriesFull, error.AtlasPixelsFull => {
                self.glyphs.clearShelf();
                try self.record(vp);
            },
            else => return err,
        };
    }

    fn record(self: *Surface, vp: viewport.ViewportMetrics) !void {
        // The first pass publishes the width that responsive groups use.
        for (0..2) |_| {
            self.builder = .init(&self.instances, &theme.LIGHT, &self.glyphs);
            _ = try ui.draw.drawWithAssets(self.app(), &self.state, vp, &self.builder, &self.actions, &self.scrolls, self.image_assets, self.font_assets);
            const width = self.actions.component_width orelse break;
            if (self.state.viewport_width == width) break;
            self.state.setViewportWidth(self.app(), width);
        }
        try self.controller.drawOverlay(&self.input, vp, &self.builder);
    }

    /// Opaque color behind the app.
    pub fn background(self: *const Surface) theme.Color {
        const packed_color = ui.resolve(self.app(), .app, .{}).background;
        var color: theme.Color = undefined;
        inline for (0..3) |i| color[i] = @as(f32, @floatFromInt((packed_color >> (24 - 8 * i)) & 255)) / 255;
        color[3] = 1;
        return color;
    }

    /// Draws the app at `width` by `height` physical pixels. Returns rows of
    /// opaque B, G, R, A bytes from the top, valid until the next frame. Null
    /// means an error that `fault` reports.
    pub fn frame(self: *Surface, width: u32, height: u32, scale: f32) ?[]const u8 {
        return self.render(width, height, scale) catch |err| {
            report(.err, "cannot draw the app: {t}", .{err});
            self.fault = err;
            return null;
        };
    }

    fn render(self: *Surface, width: u32, height: u32, scale: f32) ![]const u8 {
        const w = std.math.clamp(width, 1, cpu.MAX_FB_DIM);
        const h = std.math.clamp(height, 1, cpu.MAX_FB_DIM);
        const s = std.math.clamp(scale, viewport.min_scale_factor, viewport.max_scale_factor);
        const bytes = @as(usize, w) * h * 4;
        if (!self.dirty and self.size[0] == w and self.size[1] == h and self.scale == s) return self.pixels[0..bytes];
        if (self.pixels.len < bytes) {
            const grown = try self.gpa.alloc(u8, bytes);
            self.gpa.free(self.pixels);
            self.pixels = grown;
        }
        self.size = .{ w, h };
        self.scale = s;
        try self.draw(try .desktop(@as(f32, @floatFromInt(w)) / s, @as(f32, @floatFromInt(h)) / s, s));
        var fb = cpu.Framebuffer.initScaled(w, h, s, self.pixels[0..bytes]);
        cpu.rasterizeWithAtlases(&fb, self.builder.slice(), self.background(), &self.glyphs, &self.pictures, null);
        fb.toBgraPremulInPlace();
        self.dirty = false;
        self.updateCursor();
        return self.pixels[0..bytes];
    }
};

/// Tests check results instead of reading the log, and a target without
/// windows has nowhere to write one.
fn report(comptime level: std.log.Level, comptime fmt: []const u8, args: anytype) void {
    if (builtin.is_test or !supported) return;
    const log = std.log.scoped(.burin_host);
    switch (level) {
        .err => log.err(fmt, args),
        .warn => log.warn(fmt, args),
        .info => log.info(fmt, args),
        .debug => log.debug(fmt, args),
    }
}

fn readAsset(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, src: []const u8) ![]u8 {
    // Validation keeps component paths root-relative and free of "..".
    return dir.readFileAlloc(io, std.mem.trimStart(u8, src, "/"), gpa, .limited(64 * 1024 * 1024));
}

/// Codes of the command protocol: ASCII, plus the browser codes of a few keys.
fn commandKey(code: keymap.KeyCode) ?u8 {
    return switch (code) {
        .enter => 13,
        .escape => 27,
        .space => ' ',
        .page_up => 33,
        .page_down => 34,
        .arrow_left => 37,
        .arrow_up => 38,
        .arrow_right => 39,
        .arrow_down => 40,
        else => {
            const name = @tagName(code);
            if (name.len == 1) return name[0];
            return if (std.mem.startsWith(u8, name, "digit_")) name["digit_".len] else null;
        },
    };
}

fn printable(code: keymap.KeyCode) bool {
    return switch (code) {
        .space, .comma, .period, .slash => true,
        else => @tagName(code).len == 1 or std.mem.startsWith(u8, @tagName(code), "digit_"),
    };
}

fn shortcutKey(code: keymap.KeyCode) ?platform.ShortcutKey {
    for (std.enums.values(platform.ShortcutKey)) |known| {
        if (known != .none and keymap.KeyCode.fromShortcutKey(known) == code) return known;
    }
    return null;
}

const Example = struct {
    pub const app: ui.App = .{ .name = "Example", .command_label = "Commands", .commands = &.{
        .{ .id = 90, .title = "Open second", .action = .{ .activate = 1 } },
    }, .pages = &.{
        .{ .path = "/", .title = "First", .children = &.{
            .{ .link = .{ .id = 1, .label = "Second", .path = "/second.html" } },
            .{ .link = .{ .id = 2, .label = "Site", .path = "https://example.com/a", .external = true } },
            .{ .form = .{ .action = "/save", .children = &.{
                .{ .input = .{ .id = 3, .name = "title", .label = "Title" } },
                .{ .input = .{ .id = 4, .name = "secret", .label = "Secret", .kind = .password } },
                .{ .textarea = .{ .id = 5, .name = "note", .label = "Note" } },
            } } },
            .{ .split_compare = .{
                .id = 6,
                .label = "Compare",
                .before = .{ .label = "A", .content = &.{.{ .image = .{ .src = "/a.png", .alt = "Red", .width = 200, .height = 100, .fit = .cover } }} },
                .after = .{ .label = "B", .content = &.{.{ .image = .{ .src = "/b.png", .alt = "Blue", .width = 200, .height = 100, .fit = .cover } }} },
            } },
        } },
        .{ .path = "/second.html", .title = "Second", .children = &(@as([1]ui.Node, .{.{ .heading = "Second" }}) ++ @as([40]ui.Node, @splat(.{ .text = "Line" }))) },
    } };
};

fn exampleSurface(session: *ui.Session(Example)) !*Surface {
    session.* = .{};
    const surface = try Surface.create(std.testing.allocator, session);
    surface.idiom = .linux_freedesktop;
    return surface;
}

fn click(surface: *Surface, id: u32) !void {
    const at = surface.actions.findById(id).?.centerLogical();
    surface.event(.{ .pointer_down = .{ .x = at[0], .y = at[1], .button = 0 } });
    surface.event(.{ .pointer_up = .{ .x = at[0], .y = at[1], .button = 0 } });
    try std.testing.expect(surface.dirty);
    try std.testing.expect(surface.frame(1200, 1000, 1) != null);
}

test "a surface types, copies, navigates and scrolls with desktop events" {
    var session: ui.Session(Example) = undefined;
    const surface = try exampleSurface(&session);
    defer surface.destroy();
    const pixels = surface.frame(1200, 1000, 1).?;
    try std.testing.expectEqual(1200 * 1000 * 4, pixels.len);
    // Rows hold blue first. The default paper is 0xfaf9f5.
    try std.testing.expectEqualSlices(u8, &.{ 0xf5, 0xf9, 0xfa, 0xff }, pixels[pixels.len - 4 ..]);
    try std.testing.expect(!surface.dirty);
    try std.testing.expectEqual(pixels.ptr, surface.frame(1200, 1000, 1).?.ptr);

    try click(surface, 3);
    try std.testing.expect(!surface.key(.a, 0, ""));
    surface.event(.{ .text_input = "añ" });
    try std.testing.expect(!surface.key(.space, 0, ""));
    try std.testing.expect(surface.key(.enter, 0, ""));
    try std.testing.expectEqualStrings("añ", surface.state.value(3));
    try std.testing.expect(surface.key(.v, platform.MOD_CTRL, "!"));
    try std.testing.expect(surface.key(.x, platform.MOD_CTRL, ""));
    var actions = surface.drain();
    try std.testing.expectEqualStrings("añ!", actions[actions.len - 1].set_clipboard);
    try std.testing.expectEqualStrings("", surface.state.value(3));
    // Passwords never reach the clipboard.
    try std.testing.expect(surface.key(.tab, 0, ""));
    try std.testing.expectEqual(4, surface.state.focus);
    surface.event(.{ .text_input = "hunter2" });
    try std.testing.expect(surface.frame(1200, 1000, 1) != null);
    try std.testing.expect(surface.key(.c, platform.MOD_CTRL, ""));
    try std.testing.expectEqual(0, surface.drain().len);
    try std.testing.expect(surface.key(.tab, 0, ""));
    try std.testing.expect(surface.frame(1200, 1000, 1) != null);
    try std.testing.expect(surface.key(.enter, 0, ""));
    try std.testing.expectEqualStrings("\n", surface.state.value(5));

    try click(surface, 2);
    try std.testing.expectEqualStrings("https://example.com/a", surface.takeUrl().?);
    try std.testing.expect(surface.takeUrl() == null);
    try click(surface, 1);
    try std.testing.expectEqual(1, surface.state.page);
    actions = surface.drain();
    const titled = for (actions) |action| {
        if (action == .set_title) break true;
    } else false;
    try std.testing.expect(titled);
    try std.testing.expect(surface.frame(600, 400, 1) != null);
    try std.testing.expect(surface.key(.page_down, 0, ""));
    try std.testing.expect(surface.dirty and surface.scrolls.root.offset > 0);
    try std.testing.expect(surface.key(.end, 0, ""));
    try std.testing.expectEqual(surface.scrolls.root.max_offset, surface.scrolls.root.offset);
    try std.testing.expect(surface.key(.home, 0, ""));
    surface.event(.{ .pointer_move = .{ .x = 300, .y = 200 } });
    surface.event(.{ .scroll_wheel = .{ .node_id = 0, .dx = 0, .dy = 30, .vx = 0, .vy = 0 } });
    try std.testing.expectEqual(30, surface.scrolls.root.offset);
    try std.testing.expect(surface.key(.q, platform.MOD_CTRL, ""));
    actions = surface.drain();
    try std.testing.expect(actions[actions.len - 1] == .close_window);
}

test "a surface opens commands from the keyboard and reports cursors" {
    var session: ui.Session(Example) = undefined;
    const surface = try exampleSurface(&session);
    defer surface.destroy();
    try std.testing.expect(surface.frame(1200, 1000, 2) != null);
    const at = surface.actions.findById(6).?.centerLogical();
    surface.event(.{ .pointer_move = .{ .x = at[0], .y = at[1] } });
    try std.testing.expectEqual(platform.CursorShape.resize_ew, surface.drain()[0].set_cursor);
    try std.testing.expect(!surface.dirty);

    try std.testing.expect(surface.key(.k, platform.MOD_CTRL, ""));
    try std.testing.expect(surface.frame(1200, 1000, 2) != null);
    try std.testing.expect(!surface.key(.s, 0, "") and !surface.key(.space, 0, ""));
    surface.event(.{ .text_input = "second" });
    try std.testing.expect(surface.frame(1200, 1000, 2) != null);
    try std.testing.expect(surface.key(.enter, 0, ""));
    try std.testing.expectEqual(1, surface.state.page);
}

test "assets load from a directory and a comparison shows both images" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { []const u8, [4]u8 }{ .{ "a.png", .{ 200, 0, 0, 255 } }, .{ "b.png", .{ 0, 0, 200, 255 } } }) |file| {
        // Larger than any atlas slot, so loading must also scale it down.
        const pixels = try std.testing.allocator.alloc(u8, 900 * 600 * 4);
        defer std.testing.allocator.free(pixels);
        @memset(std.mem.bytesAsSlice([4]u8, pixels), file[1]);
        const encoded = try std.testing.allocator.alloc(u8, cpu.pngBufferSize(900, 600));
        defer std.testing.allocator.free(encoded);
        try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = try cpu.encodePng(&.init(900, 600, pixels), encoded) });
    }
    var session: ui.Session(Example) = undefined;
    const surface = try exampleSurface(&session);
    defer surface.destroy();
    try surface.loadAssets(io, tmp.dir);
    try std.testing.expectEqual(2, surface.image_assets.len);
    for (surface.image_assets) |asset| try std.testing.expectApproxEqAbs(1.5, asset.entry.aspect(), 0.001);
    const pixels = surface.frame(1200, 1000, 1).?;
    const rect = surface.actions.findById(6).?.rect;
    const row = @as(usize, @intFromFloat(rect[1] + 8)) * 1200;
    // Both images are 200 units wide at the left, under a wipe that a drag moves.
    const x: usize = @intFromFloat(rect[0] + 100);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 200, 255 }, pixels[(row + x) * 4 ..][0..4]);
    surface.event(.{ .pointer_down = .{ .x = rect[0], .y = rect[1] + 8, .button = 0 } });
    const wiped = surface.frame(1200, 1000, 1).?;
    try std.testing.expectEqualSlices(u8, &.{ 200, 0, 0, 255 }, wiped[(row + x) * 4 ..][0..4]);
}

test "every window key maps to the command protocol and shortcuts" {
    try std.testing.expectEqual('k', commandKey(.k).?);
    try std.testing.expectEqual('7', commandKey(.digit_7).?);
    try std.testing.expectEqual(27, commandKey(.escape).?);
    try std.testing.expect(commandKey(.f1) == null);
    try std.testing.expectEqual(platform.ShortcutKey.delete_forward, shortcutKey(.delete).?);
    try std.testing.expect(shortcutKey(.b) == null);
}

test {
    _ = backend;
    _ = png;
    _ = @import("host_check.zig");
}
