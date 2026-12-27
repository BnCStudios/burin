//! AppKit window for `burin.host`. Loads its frameworks at run time, so
//! cross-compiling needs no SDK. Moves events and pixels. Text comes from key
//! events, so input methods that compose text are not supported.
const std = @import("std");
const builtin = @import("builtin");
const host = @import("host.zig");
const keymap = @import("keymap.zig");
const platform = @import("platform.zig");

const Object = ?*opaque {};
const Selector = *opaque {};
const Point = extern struct { x: f64 = 0, y: f64 = 0 };
const Rect = extern struct { x: f64 = 0, y: f64 = 0, width: f64 = 0, height: f64 = 0 };

/// C functions by name, from the Objective-C runtime and Core Graphics.
const Lib = struct {
    objc_getClass: *const fn ([*:0]const u8) callconv(.c) Object,
    sel_registerName: *const fn ([*:0]const u8) callconv(.c) Selector,
    /// Cast to the signature of each method.
    objc_msgSend: *const fn () callconv(.c) void,
    objc_allocateClassPair: *const fn (Object, [*:0]const u8, usize) callconv(.c) Object,
    class_addMethod: *const fn (Object, Selector, *const anyopaque, [*:0]const u8) callconv(.c) bool,
    objc_registerClassPair: *const fn (Object) callconv(.c) void,
    objc_autoreleasePoolPush: *const fn () callconv(.c) ?*anyopaque,
    objc_autoreleasePoolPop: *const fn (?*anyopaque) callconv(.c) void,
    CFDataCreate: *const fn (?*anyopaque, [*]const u8, isize) callconv(.c) ?*anyopaque,
    CFRelease: *const fn (*anyopaque) callconv(.c) void,
    CGColorSpaceCreateDeviceRGB: *const fn () callconv(.c) ?*anyopaque,
    CGDataProviderCreateWithCFData: *const fn (?*anyopaque) callconv(.c) ?*anyopaque,
    CGImageCreate: *const fn (usize, usize, usize, usize, usize, ?*anyopaque, u32, ?*anyopaque, ?[*]const f64, bool, c_int) callconv(.c) ?*anyopaque,
};

/// Logical units for one line of a wheel without pixel precision.
const line = 40;

const Host = struct {
    surface: *host.Surface,
    io: std.Io,
    gpa: std.mem.Allocator,
    window: Object,
    view: Object,
    colors: ?*anyopaque,
    cursor: Object = null,
    open: bool = true,
    /// Painting from a delegate call must not start another paint.
    painting: bool = false,
};

var lib: Lib = undefined;
/// One window per process, reached from its delegate.
var current: ?*Host = null;

pub fn run(surface: *host.Surface, window: host.Window) !void {
    if (current != null) return error.WindowAlreadyOpen;
    var libraries: [3]std.DynLib = .{
        try .open("/usr/lib/libobjc.A.dylib"),
        try .open("/System/Library/Frameworks/AppKit.framework/AppKit"),
        try .open("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"),
    };
    inline for (@typeInfo(Lib).@"struct".field_names) |name| {
        @field(lib, name) = for (&libraries) |*library| {
            if (library.lookup(@FieldType(Lib, name), name)) |found| break found;
        } else return error.OutdatedSystem;
    }
    const pool = lib.objc_autoreleasePoolPush();
    defer lib.objc_autoreleasePoolPop(pool);

    const app = send(Object, class("NSApplication"), "sharedApplication", .{});
    _ = send(bool, app, "setActivationPolicy:", .{@as(isize, 0)});
    send(void, app, "finishLaunching", .{});
    const frame: Rect = .{ .width = @floatFromInt(window.width), .height = @floatFromInt(window.height) };
    // Titled, closable, miniaturizable, resizable and buffered.
    const style: usize = 1 | 2 | 4 | 8;
    const ns_window = send(Object, send(Object, class("NSWindow"), "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{ frame, style, @as(usize, 2), false }) orelse
        return error.WindowFailed;
    defer send(void, ns_window, "release", .{});
    send(void, ns_window, "setReleasedWhenClosed:", .{false});
    send(void, ns_window, "setAcceptsMouseMovedEvents:", .{true});
    const view = send(Object, ns_window, "contentView", .{});
    send(void, view, "setWantsLayer:", .{true});
    // The frame is the only content, so AppKit must never clear the layer.
    send(void, view, "setLayerContentsRedrawPolicy:", .{@as(isize, 0)});
    send(void, layerOf(view), "setContentsGravity:", .{string("topLeft")});

    var self: Host = .{
        .surface = surface,
        .io = window.io,
        .gpa = window.gpa,
        .window = ns_window,
        .view = view,
        .colors = lib.CGColorSpaceCreateDeviceRGB(),
    };
    defer if (self.colors) |colors| lib.CFRelease(colors);
    current = &self;
    defer current = null;
    const delegate = send(Object, try delegateClass(), "new", .{});
    defer send(void, delegate, "release", .{});
    send(void, ns_window, "setDelegate:", .{delegate});
    defer send(void, ns_window, "setDelegate:", .{@as(Object, null)});
    send(void, ns_window, "setTitle:", .{string(window.title)});
    send(void, ns_window, "center", .{});
    send(void, ns_window, "makeKeyAndOrderFront:", .{@as(Object, null)});
    send(void, app, "activateIgnoringOtherApps:", .{true});
    defer send(void, ns_window, "close", .{});

    const mode = send(Object, string("kCFRunLoopDefaultMode"), "retain", .{});
    defer send(void, mode, "release", .{});
    while (self.open) {
        const inner = lib.objc_autoreleasePoolPush();
        defer lib.objc_autoreleasePoolPop(inner);
        surface.tick(now(&self));
        settle(&self);
        paint(&self);
        if (!self.open) break;
        const until = if (surface.wakeAfter()) |ms|
            send(Object, class("NSDate"), "dateWithTimeIntervalSinceNow:", .{@as(f64, @floatFromInt(ms)) / 1000})
        else
            send(Object, class("NSDate"), "distantFuture", .{});
        const event = send(Object, app, "nextEventMatchingMask:untilDate:inMode:dequeue:", .{ @as(usize, std.math.maxInt(usize)), until, mode, true }) orelse continue;
        surface.tick(now(&self));
        if (handle(&self, event)) send(void, app, "sendEvent:", .{event});
    }
}

fn class(name: [*:0]const u8) Object {
    return lib.objc_getClass(name);
}

/// Calls a method. `objc_msgSend` takes the C signature of the method it calls.
fn send(comptime Result: type, target: Object, comptime name: [:0]const u8, args: anytype) Result {
    const selector = lib.sel_registerName(name);
    const Args = @TypeOf(args);
    return switch (args.len) {
        0 => @as(*const fn (Object, Selector) callconv(.c) Result, @ptrCast(lib.objc_msgSend))(target, selector),
        1 => @as(*const fn (Object, Selector, @FieldType(Args, "0")) callconv(.c) Result, @ptrCast(lib.objc_msgSend))(target, selector, args[0]),
        2 => @as(*const fn (Object, Selector, @FieldType(Args, "0"), @FieldType(Args, "1")) callconv(.c) Result, @ptrCast(lib.objc_msgSend))(target, selector, args[0], args[1]),
        3 => @as(*const fn (Object, Selector, @FieldType(Args, "0"), @FieldType(Args, "1"), @FieldType(Args, "2")) callconv(.c) Result, @ptrCast(lib.objc_msgSend))(target, selector, args[0], args[1], args[2]),
        4 => @as(*const fn (Object, Selector, @FieldType(Args, "0"), @FieldType(Args, "1"), @FieldType(Args, "2"), @FieldType(Args, "3")) callconv(.c) Result, @ptrCast(lib.objc_msgSend))(target, selector, args[0], args[1], args[2], args[3]),
        else => comptime unreachable,
    };
}

/// An autoreleased NSString.
fn string(text: []const u8) Object {
    const made = send(Object, send(Object, class("NSString"), "alloc", .{}), "initWithBytes:length:encoding:", .{ text.ptr, text.len, @as(usize, 4) });
    return send(Object, made, "autorelease", .{});
}

/// The bytes live as long as the current autorelease pool.
fn utf8(text: Object) []const u8 {
    if (text == null) return "";
    return std.mem.span(send(?[*:0]const u8, text, "UTF8String", .{}) orelse return "");
}

fn layerOf(view: Object) Object {
    return send(Object, view, "layer", .{});
}

/// Size of the content. Returning a rectangle needs another entry point on
/// Intel, so read it from a boxed value instead.
fn contentSize(self: *const Host) [2]f64 {
    var rect: Rect = .{};
    const value = send(Object, self.view, "valueForKey:", .{string("bounds")});
    send(void, value, "getValue:size:", .{ @as(*anyopaque, &rect), @as(usize, @sizeOf(Rect)) });
    return .{ rect.width, rect.height };
}

fn scaleOf(self: *const Host) f64 {
    return send(f64, self.window, "backingScaleFactor", .{});
}

fn now(self: *const Host) u64 {
    return @intCast(@max(0, std.Io.Timestamp.now(self.io, .awake).toMilliseconds()));
}

fn delegateClass() !Object {
    const name = "BurinHostDelegate";
    if (class(name)) |known| return known;
    const made = lib.objc_allocateClassPair(class("NSObject"), name, 0) orelse return error.WindowFailed;
    for ([_]struct { [*:0]const u8, *const anyopaque, [*:0]const u8 }{
        .{ "windowShouldClose:", &shouldClose, "c@:@" },
        .{ "windowDidResize:", &didResize, "v@:@" },
        .{ "windowDidChangeBackingProperties:", &didResize, "v@:@" },
        .{ "windowDidBecomeKey:", &didBecomeKey, "v@:@" },
        .{ "windowDidResignKey:", &didResignKey, "v@:@" },
    }) |method| {
        if (!lib.class_addMethod(made, lib.sel_registerName(method[0]), method[1], method[2])) return error.WindowFailed;
    }
    lib.objc_registerClassPair(made);
    return made;
}

/// The loop closes the window once the surface agrees.
fn shouldClose(_: Object, _: Selector, _: Object) callconv(.c) bool {
    if (current) |self| {
        self.surface.event(.close_requested);
        settle(self);
    }
    return false;
}

/// AppKit runs its own loop during a live resize, so paint from here.
fn didResize(_: Object, _: Selector, _: Object) callconv(.c) void {
    const self = current orelse return;
    const size = contentSize(self);
    const scale = scaleOf(self);
    self.surface.event(.{ .resize = .{ .width = @round(size[0] * scale), .height = @round(size[1] * scale), .scale_factor = @floatCast(scale) } });
    settle(self);
    paint(self);
}

fn didBecomeKey(_: Object, _: Selector, _: Object) callconv(.c) void {
    if (current) |self| self.surface.event(.{ .focus_changed = .{ .focused = true } });
}

fn didResignKey(_: Object, _: Selector, _: Object) callconv(.c) void {
    if (current) |self| self.surface.event(.{ .focus_changed = .{ .focused = false } });
}

/// Returns whether AppKit should also see the event.
fn handle(self: *Host, event: Object) bool {
    if (send(Object, event, "window", .{}) != self.window) return true;
    const surface = self.surface;
    const kind = send(usize, event, "type", .{});
    switch (kind) {
        1...7, 25...27 => {
            const at = send(Point, event, "locationInWindow", .{});
            const size = contentSize(self);
            // Window coordinates start at the bottom. The title bar lies above the content.
            const x: f32 = @floatCast(at.x);
            const y: f32 = @floatCast(size[1] - at.y);
            const inside = at.x >= 0 and at.x < size[0] and at.y >= 0 and at.y < size[1];
            const button: u8 = switch (kind) {
                1, 2, 6 => 0,
                3, 4, 7 => 2,
                else => 1,
            };
            switch (kind) {
                1, 3, 25 => if (inside) surface.event(.{ .pointer_down = .{ .x = x, .y = y, .button = button } }),
                2, 4, 26 => surface.event(.{ .pointer_up = .{ .x = x, .y = y, .button = button } }),
                else => {
                    surface.event(.{ .pointer_move = .{ .x = x, .y = y } });
                    if (inside and self.cursor != null) send(void, self.cursor, "set", .{});
                },
            }
            return true;
        },
        22 => {
            const unit: f64 = if (send(bool, event, "hasPreciseScrollingDeltas", .{})) 1 else line;
            surface.event(.{ .scroll_wheel = .{
                .node_id = 0,
                .dx = @floatCast(-send(f64, event, "scrollingDeltaX", .{}) * unit),
                .dy = @floatCast(-send(f64, event, "scrollingDeltaY", .{}) * unit),
                .vx = 0,
                .vy = 0,
            } });
            return false;
        },
        10 => {
            const mods = modifiers(send(usize, event, "modifierFlags", .{}));
            const code = keyCode(send(u16, event, "keyCode", .{}), utf8(send(Object, event, "charactersIgnoringModifiers", .{})));
            const board = send(Object, class("NSPasteboard"), "generalPasteboard", .{});
            const clipboard = if (code == .v and mods == platform.MOD_SUPER) utf8(send(Object, board, "stringForType:", .{string("public.utf8-plain-text")})) else "";
            if (surface.key(code, mods, clipboard) or mods & (platform.MOD_SUPER | platform.MOD_CTRL) != 0) return false;
            const text = utf8(send(Object, event, "characters", .{}));
            // Function keys report private characters from U+F700.
            const private = text.len == 3 and text[0] == 0xef and text[1] >= 0x9c and text[1] <= 0xa3;
            if (text.len != 0 and text[0] >= ' ' and text[0] != 0x7f and !private) surface.event(.{ .text_input = text });
            return false;
        },
        else => return true,
    }
}

fn modifiers(flags: usize) u8 {
    var mods: u8 = 0;
    for ([_]struct { usize, u8 }{ .{ 1 << 17, platform.MOD_SHIFT }, .{ 1 << 18, platform.MOD_CTRL }, .{ 1 << 19, platform.MOD_ALT }, .{ 1 << 20, platform.MOD_SUPER } }) |pair| {
        if (flags & pair[0] != 0) mods |= pair[1];
    }
    return mods;
}

/// Named keys have fixed codes. Letters and digits follow the user's layout.
fn keyCode(hardware: u16, text: []const u8) keymap.KeyCode {
    return switch (hardware) {
        36, 76 => .enter,
        48 => .tab,
        49 => .space,
        51 => .backspace,
        53 => .escape,
        115 => .home,
        116 => .page_up,
        117 => .delete,
        119 => .end,
        121 => .page_down,
        123 => .arrow_left,
        124 => .arrow_right,
        125 => .arrow_down,
        126 => .arrow_up,
        else => if (text.len != 1) .none else switch (std.ascii.toLower(text[0])) {
            'a'...'z' => |c| @fromBackingInt(@as(u16, c - 'a') + @backingInt(keymap.KeyCode.a)),
            '0'...'9' => |c| @fromBackingInt(@as(u16, c - '0') + @backingInt(keymap.KeyCode.digit_0)),
            ',' => .comma,
            '.' => .period,
            '/' => .slash,
            else => .none,
        },
    };
}

/// Carry out what the surface asked for.
fn settle(self: *Host) void {
    for (self.surface.drain()) |action| switch (action) {
        .set_title => |title| send(void, self.window, "setTitle:", .{string(title)}),
        .set_clipboard => |text| {
            const board = send(Object, class("NSPasteboard"), "generalPasteboard", .{});
            _ = send(isize, board, "clearContents", .{});
            _ = send(bool, board, "setString:forType:", .{ string(text), string("public.utf8-plain-text") });
        },
        .set_cursor => |shape| {
            // Shared objects that AppKit keeps alive.
            self.cursor = switch (shape) {
                inline else => |known| send(Object, class("NSCursor"), known.macosSelectorName(), .{}),
            };
            send(void, self.cursor, "set", .{});
        },
        .close_window => self.open = false,
        else => {},
    };
    if (self.surface.takeUrl()) |url| {
        const address = send(Object, class("NSURL"), "URLWithString:", .{string(url)});
        if (address != null) _ = send(bool, send(Object, class("NSWorkspace"), "sharedWorkspace", .{}), "openURL:", .{address});
    }
    if (self.surface.fault != null) self.open = false;
}

fn paint(self: *Host) void {
    if (!self.surface.dirty or self.painting) return;
    self.painting = true;
    defer self.painting = false;
    const size = contentSize(self);
    const scale = scaleOf(self);
    const pixels = self.surface.frame(@round(size[0] * scale), @round(size[1] * scale), @floatCast(scale)) orelse return;
    const w, const h = self.surface.size;
    // The window server reads the image later, so it needs its own copy.
    const data = lib.CFDataCreate(null, pixels.ptr, @intCast(pixels.len)) orelse return;
    defer lib.CFRelease(data);
    const provider = lib.CGDataProviderCreateWithCFData(data) orelse return;
    defer lib.CFRelease(provider);
    // 32-bit little-endian words without alpha: B, G, R, unused.
    const image = lib.CGImageCreate(w, h, 8, 32, @as(usize, w) * 4, self.colors, 2 << 12 | 6, provider, null, false, 0) orelse return;
    defer lib.CFRelease(image);
    const layer = layerOf(self.view);
    send(void, layer, "setContentsScale:", .{scale});
    send(void, layer, "setContents:", .{image});
}

comptime {
    // `objc_msgSend` returns a point in registers on both processors.
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) @compileError("unsupported Mac processor");
}
