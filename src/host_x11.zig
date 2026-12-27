//! X11 window for `burin.host`, also used through XWayland. Loads libX11 at
//! run time, so building needs no system headers. Moves events and pixels.
const std = @import("std");
const builtin = @import("builtin");
const host = @import("host.zig");
const keymap = @import("keymap.zig");
const platform = @import("platform.zig");
const shell = @import("shell.zig");

const Id = c_ulong;
const Display = opaque {};
const Any = extern struct { type: c_int, serial: c_ulong, sent: c_int, display: ?*Display, window: Id };
/// Shared by key, button and motion events up to `detail`.
const Pointer = extern struct {
    any: Any,
    root: Id,
    subwindow: Id,
    time: c_ulong,
    x: c_int,
    y: c_int,
    x_root: c_int,
    y_root: c_int,
    state: c_uint,
    detail: c_uint,
    same_screen: c_int,
};
const Configure = extern struct { any: Any, window: Id, x: c_int, y: c_int, width: c_int, height: c_int, border: c_int, above: Id, override: c_int };
const ClientMessage = extern struct { any: Any, message_type: Id, format: c_int, data: [5]c_long };
const SelectionRequest = extern struct { any: Any, requestor: Id, selection: Id, target: Id, property: Id, time: c_ulong };
/// `any.window` is the requestor.
const Selection = extern struct { any: Any, selection: Id, target: Id, property: Id, time: c_ulong };
const Event = extern union { any: Any, pointer: Pointer, configure: Configure, client: ClientMessage, request: SelectionRequest, selection: Selection, pad: [24]c_long };
const VisualInfo = extern struct {
    visual: ?*anyopaque,
    id: Id,
    screen: c_int,
    depth: c_int,
    class: c_int,
    red: c_ulong,
    green: c_ulong,
    blue: c_ulong,
    colormap_size: c_int,
    bits: c_int,
};
const Attributes = extern struct {
    background_pixmap: Id = 0,
    background_pixel: c_ulong = 0,
    border_pixmap: Id = 0,
    border_pixel: c_ulong = 0,
    bit_gravity: c_int = 0,
    win_gravity: c_int = 0,
    backing_store: c_int = 0,
    backing_planes: c_ulong = 0,
    backing_pixel: c_ulong = 0,
    save_under: c_int = 0,
    event_mask: c_long = 0,
    do_not_propagate: c_long = 0,
    override_redirect: c_int = 0,
    colormap: Id = 0,
    cursor: Id = 0,
};
const Image = extern struct {
    width: c_int,
    height: c_int,
    offset: c_int,
    format: c_int,
    data: ?[*]const u8,
    byte_order: c_int,
    unit: c_int,
    bit_order: c_int,
    pad: c_int,
    depth: c_int,
    bytes_per_line: c_int,
    bits_per_pixel: c_int,
    red: c_ulong,
    green: c_ulong,
    blue: c_ulong,
    object: ?*anyopaque,
    create: ?*const anyopaque,
    destroy: *const fn (*Image) callconv(.c) c_int,
};

/// Entry points of libX11 by name.
const Lib = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XCloseDisplay: *const fn (*Display) callconv(.c) c_int,
    XDefaultScreen: *const fn (*Display) callconv(.c) c_int,
    XRootWindow: *const fn (*Display, c_int) callconv(.c) Id,
    XMatchVisualInfo: *const fn (*Display, c_int, c_int, c_int, *VisualInfo) callconv(.c) c_int,
    XCreateColormap: *const fn (*Display, Id, ?*anyopaque, c_int) callconv(.c) Id,
    XCreateWindow: *const fn (*Display, Id, c_int, c_int, c_uint, c_uint, c_uint, c_int, c_uint, ?*anyopaque, c_ulong, *const Attributes) callconv(.c) Id,
    XDestroyWindow: *const fn (*Display, Id) callconv(.c) c_int,
    XMapWindow: *const fn (*Display, Id) callconv(.c) c_int,
    XStoreName: *const fn (*Display, Id, [*:0]const u8) callconv(.c) c_int,
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) Id,
    XSetWMProtocols: *const fn (*Display, Id, *const Id, c_int) callconv(.c) c_int,
    XChangeProperty: *const fn (*Display, Id, Id, Id, c_int, c_int, ?*const anyopaque, c_int) callconv(.c) c_int,
    XGetWindowProperty: *const fn (*Display, Id, Id, c_long, c_long, c_int, Id, *Id, *c_int, *c_ulong, *c_ulong, *?[*]u8) callconv(.c) c_int,
    XFree: *const fn (?*anyopaque) callconv(.c) c_int,
    XCreateGC: *const fn (*Display, Id, c_ulong, ?*anyopaque) callconv(.c) ?*anyopaque,
    XCreateImage: *const fn (*Display, ?*anyopaque, c_uint, c_int, c_int, ?[*]const u8, c_uint, c_uint, c_int, c_int) callconv(.c) ?*Image,
    XPutImage: *const fn (*Display, Id, ?*anyopaque, *Image, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XPending: *const fn (*Display) callconv(.c) c_int,
    XNextEvent: *const fn (*Display, *Event) callconv(.c) c_int,
    XCheckTypedWindowEvent: *const fn (*Display, Id, c_int, *Event) callconv(.c) c_int,
    XSendEvent: *const fn (*Display, Id, c_int, c_long, *Event) callconv(.c) c_int,
    XFlush: *const fn (*Display) callconv(.c) c_int,
    XConnectionNumber: *const fn (*Display) callconv(.c) c_int,
    XFilterEvent: *const fn (*Event, Id) callconv(.c) c_int,
    XLookupKeysym: *const fn (*Pointer, c_int) callconv(.c) c_ulong,
    XLookupString: *const fn (*Pointer, [*]u8, c_int, ?*c_ulong, ?*anyopaque) callconv(.c) c_int,
    Xutf8LookupString: *const fn (*anyopaque, *Pointer, [*]u8, c_int, ?*c_ulong, *c_int) callconv(.c) c_int,
    XSetLocaleModifiers: *const fn ([*:0]const u8) callconv(.c) ?[*:0]const u8,
    XOpenIM: *const fn (*Display, ?*anyopaque, ?[*:0]const u8, ?[*:0]const u8) callconv(.c) ?*anyopaque,
    XCreateIC: *const fn (*anyopaque, ...) callconv(.c) ?*anyopaque,
    XSetICFocus: *const fn (*anyopaque) callconv(.c) void,
    XUnsetICFocus: *const fn (*anyopaque) callconv(.c) void,
    XCreateFontCursor: *const fn (*Display, c_uint) callconv(.c) Id,
    XDefineCursor: *const fn (*Display, Id, Id) callconv(.c) c_int,
    XFreeCursor: *const fn (*Display, Id) callconv(.c) c_int,
    XSetSelectionOwner: *const fn (*Display, Id, Id, c_ulong) callconv(.c) c_int,
    XConvertSelection: *const fn (*Display, Id, Id, Id, Id, c_ulong) callconv(.c) c_int,
    XResourceManagerString: *const fn (*Display) callconv(.c) ?[*:0]const u8,

    fn load(dynamic: *std.DynLib) !Lib {
        var lib: Lib = undefined;
        inline for (@typeInfo(Lib).@"struct".field_names) |name| {
            @field(lib, name) = dynamic.lookup(@FieldType(Lib, name), name) orelse return error.OutdatedX11;
        }
        return lib;
    }
};

const atom = 4; // XA_ATOM
const string = 31; // XA_STRING
/// Logical units for one notch of the wheel.
const notch = 80;
const paste_timeout_ms = 500;
const max_paste = 1 << 20;

const Host = struct {
    surface: *host.Surface,
    io: std.Io,
    gpa: std.mem.Allocator,
    x: Lib,
    display: *Display,
    window: Id,
    visual: VisualInfo,
    gc: ?*anyopaque,
    context: ?*anyopaque,
    scale: f32,
    size: [2]u32,
    exposed: bool = true,
    open: bool = true,
    cursor: Id = 0,
    /// What this window offers to other programs.
    clipboard: []u8 = &.{},
    owned: bool = false,
    /// Server time of the last input, which selections require.
    time: c_ulong = 0,
    delete: Id,
    protocols: Id,
    utf8: Id,
    selection: Id,
    targets: Id,
    transfer: Id,
};

pub fn run(surface: *host.Surface, window: host.Window) !void {
    if (!builtin.link_libc) @compileError("burin.host loads libX11, so set link_libc on the module that calls it");
    if (builtin.abi.isMusl() and builtin.link_mode == .static) @compileError("a static program cannot load libX11. Target linux-gnu or link dynamically");
    var dynamic = std.DynLib.open("libX11.so.6") catch return error.X11NotInstalled;
    defer dynamic.close();
    const x: Lib = try .load(&dynamic);
    // Input methods read the user's locale.
    _ = std.c.setlocale(.CTYPE, "");
    const display = x.XOpenDisplay(null) orelse return error.NoDisplay;
    defer _ = x.XCloseDisplay(display);

    const screen = x.XDefaultScreen(display);
    const root = x.XRootWindow(display, screen);
    var visual: VisualInfo = undefined;
    // Frames are 32-bit little-endian words with red in the third byte.
    if (x.XMatchVisualInfo(display, screen, 24, 4, &visual) == 0 or visual.red != 0xff0000 or visual.green != 0xff00 or visual.blue != 0xff)
        return error.TrueColorRequired;
    const scale = scaleOf(x.XResourceManagerString(display));
    const size: [2]u32 = .{ @round(@as(f32, @floatFromInt(window.width)) * scale), @round(@as(f32, @floatFromInt(window.height)) * scale) };
    const attributes: Attributes = .{
        // Keys, buttons, motion, exposure, structure and focus.
        .event_mask = 1 << 0 | 1 << 2 | 1 << 3 | 1 << 6 | 1 << 15 | 1 << 17 | 1 << 21,
        .colormap = x.XCreateColormap(display, root, visual.visual, 0),
        // Keep old pixels in place while a resize waits for its frame.
        .bit_gravity = 1,
    };
    const id = x.XCreateWindow(display, root, 0, 0, size[0], size[1], 0, visual.depth, 1, visual.visual, 1 << 0 | 1 << 3 | 1 << 4 | 1 << 11 | 1 << 13, &attributes);
    defer _ = x.XDestroyWindow(display, id);

    var self: Host = .{
        .surface = surface,
        .io = window.io,
        .gpa = window.gpa,
        .x = x,
        .display = display,
        .window = id,
        .visual = visual,
        .gc = x.XCreateGC(display, id, 0, null),
        .context = null,
        .scale = scale,
        .size = size,
        .delete = x.XInternAtom(display, "WM_DELETE_WINDOW", 0),
        .protocols = x.XInternAtom(display, "WM_PROTOCOLS", 0),
        .utf8 = x.XInternAtom(display, "UTF8_STRING", 0),
        .selection = x.XInternAtom(display, "CLIPBOARD", 0),
        .targets = x.XInternAtom(display, "TARGETS", 0),
        .transfer = x.XInternAtom(display, "BURIN_CLIPBOARD", 0),
    };
    defer self.gpa.free(self.clipboard);
    if (x.XSetLocaleModifiers("") != null) if (x.XOpenIM(display, null, null, null)) |method| {
        // No preedit or status area of our own: the input method draws both.
        const style: c_ulong = 0x0008 | 0x0400;
        self.context = x.XCreateIC(method, "inputStyle", style, "clientWindow", id, "focusWindow", id, @as(?*anyopaque, null));
    };
    _ = x.XSetWMProtocols(display, id, &self.delete, 1);
    const class = "burin\x00Burin\x00";
    _ = x.XChangeProperty(display, id, x.XInternAtom(display, "WM_CLASS", 0), string, 8, 0, class, class.len);
    setTitle(&self, window.title);
    _ = x.XMapWindow(display, id);

    while (self.open) {
        while (self.open and x.XPending(display) > 0) {
            var event: Event = undefined;
            _ = x.XNextEvent(display, &event);
            if (x.XFilterEvent(&event, 0) != 0) continue;
            surface.tick(now(&self));
            handle(&self, &event);
            settle(&self);
        }
        if (!self.open) break;
        surface.tick(now(&self));
        settle(&self);
        if (surface.dirty or self.exposed) {
            paint(&self);
            settle(&self);
        }
        // Painting can read events, and the queue must be empty before the wait.
        if (!self.open or x.XPending(display) > 0) continue;
        try wait(&self, surface.wakeAfter());
    }
}

fn now(self: *const Host) u64 {
    return @intCast(@max(0, std.Io.Timestamp.now(self.io, .awake).toMilliseconds()));
}

fn wait(self: *const Host, timeout_ms: ?u32) !void {
    var fds = [_]std.posix.pollfd{.{ .fd = self.x.XConnectionNumber(self.display), .events = std.posix.POLL.IN, .revents = 0 }};
    _ = try std.posix.poll(&fds, if (timeout_ms) |ms| @intCast(@min(ms, std.math.maxInt(i32))) else -1);
}

/// `Xft.dpi` is the only scale that every desktop publishes to X11 programs.
fn scaleOf(resources: ?[*:0]const u8) f32 {
    var lines = std.mem.tokenizeScalar(u8, std.mem.span(resources orelse return 1), '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "Xft.dpi:")) continue;
        const dpi = std.fmt.parseFloat(f32, std.mem.trim(u8, line["Xft.dpi:".len..], " \t")) catch return 1;
        return if (std.math.isFinite(dpi)) std.math.clamp(dpi / 96, 1, 4) else 1;
    }
    return 1;
}

fn setTitle(self: *Host, title: []const u8) void {
    const x = &self.x;
    var buffer: [256]u8 = undefined;
    _ = x.XStoreName(self.display, self.window, std.fmt.bufPrintSentinel(&buffer, "{s}", .{title[0..@min(title.len, buffer.len - 1)]}, 0) catch unreachable);
    _ = x.XChangeProperty(self.display, self.window, x.XInternAtom(self.display, "_NET_WM_NAME", 0), self.utf8, 8, 0, title.ptr, @intCast(title.len));
}

fn handle(self: *Host, event: *Event) void {
    const x = &self.x;
    const surface = self.surface;
    switch (event.any.type) {
        2 => { // KeyPress
            self.time = event.pointer.time;
            const mods = modifiers(event.pointer.state);
            // Other layouts keep their Latin letters in the second group.
            var code = keyCode(x.XLookupKeysym(&event.pointer, 0));
            if (code == .none) code = keyCode(x.XLookupKeysym(&event.pointer, 2));
            const text: []u8 = if (code == .v and mods == platform.MOD_CTRL) paste(self) else &.{};
            defer self.gpa.free(text);
            if (surface.key(code, mods, text)) return;
            if (mods & (platform.MOD_CTRL | platform.MOD_ALT | platform.MOD_SUPER) == 0) typeText(self, &event.pointer);
        },
        4, 5 => { // ButtonPress, ButtonRelease
            self.time = event.pointer.time;
            const at = logical(self, event);
            const down = event.any.type == 4;
            switch (event.pointer.detail) {
                1, 2, 3 => |number| surface.event(if (down)
                    .{ .pointer_down = .{ .x = at[0], .y = at[1], .button = @intCast(number - 1) } }
                else
                    .{ .pointer_up = .{ .x = at[0], .y = at[1], .button = @intCast(number - 1) } }),
                4, 5 => |number| if (down) surface.event(.{ .scroll_wheel = .{ .node_id = 0, .dx = 0, .dy = if (number == 4) -notch else notch, .vx = 0, .vy = 0 } }),
                6, 7 => |number| if (down) surface.event(.{ .scroll_wheel = .{ .node_id = 0, .dx = if (number == 6) -notch else notch, .dy = 0, .vx = 0, .vy = 0 } }),
                else => {},
            }
        },
        6 => { // MotionNotify
            const at = logical(self, event);
            surface.event(.{ .pointer_move = .{ .x = at[0], .y = at[1] } });
        },
        9, 10 => { // FocusIn, FocusOut
            const focused = event.any.type == 9;
            if (self.context) |context| if (focused) x.XSetICFocus(context) else x.XUnsetICFocus(context);
            surface.event(.{ .focus_changed = .{ .focused = focused } });
        },
        12 => self.exposed = true, // Expose
        22 => { // ConfigureNotify
            const size: [2]u32 = .{ @intCast(@max(1, event.configure.width)), @intCast(@max(1, event.configure.height)) };
            if (std.meta.eql(size, self.size)) return;
            self.size = size;
            surface.event(.{ .resize = .{ .width = size[0], .height = size[1], .scale_factor = self.scale } });
        },
        29 => self.owned = false, // SelectionClear
        30 => offer(self, &event.request), // SelectionRequest
        33 => if (event.client.message_type == self.protocols and event.client.data[0] == @as(c_long, @bitCast(self.delete))) surface.event(.close_requested),
        else => {},
    }
}

fn logical(self: *const Host, event: *const Event) [2]f32 {
    return .{ @as(f32, @floatFromInt(event.pointer.x)) / self.scale, @as(f32, @floatFromInt(event.pointer.y)) / self.scale };
}

fn typeText(self: *Host, key: *Pointer) void {
    var buffer: [128]u8 = undefined;
    var latin: [64]u8 = undefined;
    const text = if (self.context) |context| blk: {
        var status: c_int = 0;
        const len = self.x.Xutf8LookupString(context, key, &buffer, buffer.len, null, &status);
        // Status 2 is text and 4 is text with a key.
        if (len <= 0 or (status != 2 and status != 4)) return;
        break :blk buffer[0..@intCast(len)];
    } else blk: {
        // Without an input method the text is Latin-1.
        const len: usize = @intCast(@max(0, self.x.XLookupString(key, &latin, latin.len, null, null)));
        var end: usize = 0;
        for (latin[0..len]) |byte| end += std.unicode.utf8Encode(byte, buffer[end..]) catch return;
        break :blk buffer[0..end];
    };
    if (text.len == 0 or text[0] < ' ' or text[0] == 0x7f) return;
    self.surface.event(.{ .text_input = text });
}

fn modifiers(state: c_uint) u8 {
    var mods: u8 = 0;
    for ([_]struct { c_uint, u8 }{ .{ 1 << 0, platform.MOD_SHIFT }, .{ 1 << 2, platform.MOD_CTRL }, .{ 1 << 3, platform.MOD_ALT }, .{ 1 << 6, platform.MOD_SUPER } }) |pair| {
        if (state & pair[0] != 0) mods |= pair[1];
    }
    return mods;
}

fn keyCode(keysym: c_ulong) keymap.KeyCode {
    return switch (keysym) {
        'a'...'z' => @fromBackingInt(@as(u16, @intCast(keysym - 'a')) + @backingInt(keymap.KeyCode.a)),
        '0'...'9' => @fromBackingInt(@as(u16, @intCast(keysym - '0')) + @backingInt(keymap.KeyCode.digit_0)),
        0xffbe...0xffc9 => @fromBackingInt(@as(u16, @intCast(keysym - 0xffbe)) + @backingInt(keymap.KeyCode.f1)),
        ' ' => .space,
        ',' => .comma,
        '.' => .period,
        '/' => .slash,
        0xff08 => .backspace,
        0xff09, 0xfe20 => .tab,
        0xff0d, 0xff8d => .enter,
        0xff1b => .escape,
        0xff50 => .home,
        0xff51 => .arrow_left,
        0xff52 => .arrow_up,
        0xff53 => .arrow_right,
        0xff54 => .arrow_down,
        0xff55 => .page_up,
        0xff56 => .page_down,
        0xff57 => .end,
        0xffff => .delete,
        else => .none,
    };
}

/// Glyphs of the standard X cursor font.
fn cursorGlyph(shape: platform.CursorShape) c_uint {
    return switch (shape) {
        .arrow => 68,
        .pointer_hand => 60,
        .ibeam_text => 152,
        .resize_ew => 108,
        .resize_ns => 116,
        .grab, .grabbing => 52,
        .crosshair => 34,
        .not_allowed => 0,
    };
}

/// Carry out what the surface asked for.
fn settle(self: *Host) void {
    const x = &self.x;
    for (self.surface.drain()) |action| switch (action) {
        .set_title => |title| setTitle(self, title),
        .set_clipboard => |text| {
            const kept = self.gpa.dupe(u8, text) catch continue;
            self.gpa.free(self.clipboard);
            self.clipboard = kept;
            self.owned = true;
            _ = x.XSetSelectionOwner(self.display, self.selection, self.window, self.time);
        },
        .set_cursor => |shape| {
            const cursor = x.XCreateFontCursor(self.display, cursorGlyph(shape));
            _ = x.XDefineCursor(self.display, self.window, cursor);
            if (self.cursor != 0) _ = x.XFreeCursor(self.display, self.cursor);
            self.cursor = cursor;
        },
        .close_window => self.open = false,
        else => {},
    };
    if (self.surface.takeUrl()) |url| {
        // The launcher hands the address to the browser and exits on its own.
        _ = std.process.spawn(self.io, .{ .argv = &.{ "xdg-open", url } }) catch |err|
            std.log.scoped(.burin_host).warn("cannot open {s}: {t}", .{ url, err });
    }
    if (self.surface.fault != null) self.open = false;
}

fn paint(self: *Host) void {
    const x = &self.x;
    self.exposed = false;
    const pixels = self.surface.frame(self.size[0], self.size[1], self.scale) orelse return;
    const w, const h = self.surface.size;
    const image = x.XCreateImage(self.display, self.visual.visual, @intCast(self.visual.depth), 2, 0, pixels.ptr, w, h, 32, @intCast(w * 4)) orelse return;
    image.byte_order = 0;
    _ = x.XPutImage(self.display, self.window, self.gc, image, 0, 0, 0, 0, w, h);
    image.data = null; // The surface owns the pixels.
    _ = image.destroy(image);
    _ = x.XFlush(self.display);
}

/// Answer a program that pastes what was copied here.
fn offer(self: *Host, request: *const SelectionRequest) void {
    const x = &self.x;
    var reply: Event = .{ .selection = .{
        .any = .{ .type = 31, .serial = 0, .sent = 1, .display = self.display, .window = request.requestor },
        .selection = request.selection,
        .target = request.target,
        .property = if (request.property != 0) request.property else request.target,
        .time = request.time,
    } };
    const property = reply.selection.property;
    if (!self.owned) {
        reply.selection.property = 0;
    } else if (request.target == self.targets) {
        const supported = [_]Id{ self.targets, self.utf8 };
        _ = x.XChangeProperty(self.display, request.requestor, property, atom, 32, 0, &supported, supported.len);
    } else if (request.target == self.utf8) {
        _ = x.XChangeProperty(self.display, request.requestor, property, self.utf8, 8, 0, self.clipboard.ptr, @intCast(self.clipboard.len));
    } else reply.selection.property = 0;
    _ = x.XSendEvent(self.display, request.requestor, 0, 0, &reply);
}

/// Clipboard text, or an empty slice when its owner does not answer in time.
fn paste(self: *Host) []u8 {
    const x = &self.x;
    if (self.owned) return self.gpa.dupe(u8, self.clipboard) catch &.{};
    var event: Event = undefined;
    // An answer that came too late for an earlier paste is not this one.
    while (x.XCheckTypedWindowEvent(self.display, self.window, 31, &event) != 0) {}
    _ = x.XConvertSelection(self.display, self.selection, self.utf8, self.transfer, self.window, self.time);
    _ = x.XFlush(self.display);
    const deadline = now(self) + paste_timeout_ms;
    while (x.XCheckTypedWindowEvent(self.display, self.window, 31, &event) == 0) {
        const at = now(self);
        if (at >= deadline) return &.{};
        // Other events can already be queued, so wake often instead of waiting on the socket.
        wait(self, @min(10, deadline - at)) catch return &.{};
    }
    if (event.selection.property == 0) return &.{};
    var kind: Id = 0;
    var format: c_int = 0;
    var count: c_ulong = 0;
    var left: c_ulong = 0;
    var data: ?[*]u8 = null;
    if (x.XGetWindowProperty(self.display, self.window, self.transfer, 0, max_paste / 4, 1, 0, &kind, &format, &count, &left, &data) != 0) return &.{};
    defer if (data) |bytes| {
        _ = x.XFree(bytes);
    };
    if (kind != self.utf8 or format != 8) return &.{};
    return self.gpa.dupe(u8, (data orelse return &.{})[0..count]) catch &.{};
}

test "the desktop scale comes from the X resources" {
    try std.testing.expectEqual(1, scaleOf(null));
    try std.testing.expectEqual(1, scaleOf("Xcursor.size:\t24\n"));
    try std.testing.expectEqual(2, scaleOf("Xcursor.size:\t24\nXft.dpi:\t192\nXft.hinting:\t1\n"));
    try std.testing.expectEqual(1, scaleOf("Xft.dpi: none\n"));
}

test "keysyms map to window keys" {
    try std.testing.expectEqual(keymap.KeyCode.k, keyCode('k'));
    try std.testing.expectEqual(keymap.KeyCode.digit_9, keyCode('9'));
    try std.testing.expectEqual(keymap.KeyCode.f12, keyCode(0xffc9));
    try std.testing.expectEqual(keymap.KeyCode.none, keyCode(0xffe1));
    try std.testing.expectEqual(platform.MOD_SHIFT | platform.MOD_CTRL, modifiers(1 | 4 | 2));
}
