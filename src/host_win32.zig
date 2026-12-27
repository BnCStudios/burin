//! Win32 window for `burin.host`. Moves events and pixels, nothing else.
const std = @import("std");
const host = @import("host.zig");
const keymap = @import("keymap.zig");
const platform = @import("platform.zig");
const shell = @import("shell.zig");

const Handle = ?*opaque {};
const Rect = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };
const Point = extern struct { x: i32, y: i32 };
const Proc = *const fn (Handle, u32, usize, isize) callconv(.winapi) isize;
const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    proc: Proc,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    module: Handle,
    icon: Handle = null,
    cursor: Handle = null,
    background: Handle = null,
    menu: ?[*:0]const u16 = null,
    name: [*:0]const u16,
    small_icon: Handle = null,
};
const Message = extern struct { window: Handle, id: u32, wparam: usize, lparam: isize, time: u32, point: Point, private: u32 };
const Paint = extern struct { dc: Handle, erase: i32, rect: Rect, restore: i32, update: i32, reserved: [32]u8 };
/// BITMAPINFOHEADER. A negative height puts the first row at the top.
const Bitmap = extern struct {
    size: u32 = @sizeOf(Bitmap),
    width: i32,
    height: i32,
    planes: u16 = 1,
    bits: u16 = 32,
    compression: u32 = 0,
    image_size: u32 = 0,
    x_density: i32 = 0,
    y_density: i32 = 0,
    colors_used: u32 = 0,
    colors_important: u32 = 0,
};

extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) Handle;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GlobalAlloc(u32, usize) callconv(.winapi) Handle;
extern "kernel32" fn GlobalFree(Handle) callconv(.winapi) Handle;
extern "kernel32" fn GlobalLock(Handle) callconv(.winapi) ?[*]align(2) u8;
extern "kernel32" fn GlobalUnlock(Handle) callconv(.winapi) i32;
extern "kernel32" fn GlobalSize(Handle) callconv(.winapi) usize;
extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) i32;
extern "user32" fn GetDpiForWindow(Handle) callconv(.winapi) u32;
extern "user32" fn AdjustWindowRectExForDpi(*Rect, u32, i32, u32, u32) callconv(.winapi) i32;
extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn UnregisterClassW([*:0]const u16, Handle) callconv(.winapi) i32;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, Handle, Handle, Handle, ?*anyopaque) callconv(.winapi) Handle;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(Handle, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn ShowWindow(Handle, i32) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(Handle, Handle, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn SetWindowTextW(Handle, [*:0]const u16) callconv(.winapi) i32;
extern "user32" fn GetMessageW(*Message, Handle, u32, u32) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(*const Message) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) isize;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn InvalidateRect(Handle, ?*const Rect, i32) callconv(.winapi) i32;
extern "user32" fn BeginPaint(Handle, *Paint) callconv(.winapi) Handle;
extern "user32" fn EndPaint(Handle, *const Paint) callconv(.winapi) i32;
extern "user32" fn GetClientRect(Handle, *Rect) callconv(.winapi) i32;
extern "user32" fn LoadCursorW(Handle, usize) callconv(.winapi) Handle;
extern "user32" fn SetCursor(Handle) callconv(.winapi) Handle;
extern "user32" fn SetCapture(Handle) callconv(.winapi) Handle;
extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
extern "user32" fn SetTimer(Handle, usize, u32, ?*anyopaque) callconv(.winapi) usize;
extern "user32" fn KillTimer(Handle, usize) callconv(.winapi) i32;
extern "user32" fn OpenClipboard(Handle) callconv(.winapi) i32;
extern "user32" fn CloseClipboard() callconv(.winapi) i32;
extern "user32" fn EmptyClipboard() callconv(.winapi) i32;
extern "user32" fn GetClipboardData(u32) callconv(.winapi) Handle;
extern "user32" fn SetClipboardData(u32, Handle) callconv(.winapi) Handle;
extern "gdi32" fn SetDIBitsToDevice(Handle, i32, i32, u32, u32, i32, i32, u32, u32, [*]const u8, *const Bitmap, u32) callconv(.winapi) i32;
extern "shell32" fn ShellExecuteW(Handle, ?[*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) isize;

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("BurinHost");
const overlapped_window = 0x00CF0000;
const use_default: i32 = std.math.minInt(i32);
const cf_unicodetext = 13;
const timer_id = 1;
/// Logical units for one notch of the wheel.
const notch = 80.0;

const Host = struct {
    surface: *host.Surface,
    gpa: std.mem.Allocator,
    window: Handle = null,
    scale: f32 = 1,
    cursor: Handle = null,
    /// First half of a character outside the basic plane.
    high: u16 = 0,
    /// The surface used the last key press, so it must not also type.
    consumed: bool = false,
    fault: ?anyerror = null,
};

/// One window per process, reached from the window procedure.
var current: ?*Host = null;

pub fn run(surface: *host.Surface, window: host.Window) !void {
    if (current != null) return error.WindowAlreadyOpen;
    _ = SetProcessDpiAwarenessContext(-4); // Per monitor v2. Fails harmlessly when a manifest decided.
    const module = GetModuleHandleW(null);
    if (RegisterClassExW(&.{ .proc = procedure, .module = module, .name = class_name }) == 0) return error.WindowClassFailed;
    defer _ = UnregisterClassW(class_name, module);

    var self: Host = .{ .surface = surface, .gpa = window.gpa, .cursor = LoadCursorW(null, platform.CursorShape.arrow.win32ResourceId()) };
    current = &self;
    defer current = null;
    var buffer: [256]u16 = undefined;
    const hwnd = CreateWindowExW(0, class_name, wide(window.title, &buffer), overlapped_window, use_default, use_default, use_default, use_default, null, null, module, null) orelse
        return error.WindowFailed;
    self.window = hwnd;
    const dpi = GetDpiForWindow(hwnd);
    self.scale = scaleOf(dpi);
    var rect: Rect = .{
        .right = @round(@as(f32, @floatFromInt(window.width)) * self.scale),
        .bottom = @round(@as(f32, @floatFromInt(window.height)) * self.scale),
    };
    _ = AdjustWindowRectExForDpi(&rect, overlapped_window, 0, 0, dpi);
    _ = SetWindowPos(hwnd, null, 0, 0, rect.right - rect.left, rect.bottom - rect.top, 0x0016); // No move, order or activation.
    _ = ShowWindow(hwnd, 5);

    var message: Message = undefined;
    while (true) {
        const result = GetMessageW(&message, null, 0, 0);
        if (result == 0) break;
        if (result < 0) return error.MessageLoopFailed;
        self.consumed = false;
        _ = DispatchMessageW(&message);
        // Translating posts the text of a key press, which a shortcut must not type.
        if (!self.consumed) _ = TranslateMessage(&message);
    }
    if (self.fault) |err| return err;
}

fn procedure(window: Handle, id: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    const self = current orelse return DefWindowProcW(window, id, wparam, lparam);
    // Creation sends messages before the window is known.
    if (self.window == null) return DefWindowProcW(window, id, wparam, lparam);
    return handle(self, id, wparam, lparam) orelse DefWindowProcW(window, id, wparam, lparam);
}

fn scaleOf(dpi: u32) f32 {
    return @as(f32, @floatFromInt(if (dpi == 0) 96 else dpi)) / 96;
}

fn wide(text: []const u8, buffer: []u16) [:0]const u16 {
    const len = shell.decodeUtf8ToUtf16Slice(text, buffer);
    buffer[len] = 0;
    return buffer[0..len :0];
}

/// Signed 16-bit halves of a message parameter.
fn low(value: isize) i16 {
    return @truncate(value);
}

fn high(value: isize) i16 {
    return @truncate(value >> 16);
}

fn handle(self: *Host, id: u32, wparam: usize, lparam: isize) ?isize {
    self.surface.tick(GetTickCount64());
    const ev: shell.DesktopEvent = switch (id) {
        0x0002 => { // WM_DESTROY
            PostQuitMessage(0);
            return 0;
        },
        0x000F => { // WM_PAINT
            paint(self);
            settle(self);
            return 0;
        },
        0x0014 => return 1, // WM_ERASEBKGND
        0x0020 => { // WM_SETCURSOR, over the content
            if (low(lparam) != 1) return null;
            _ = SetCursor(self.cursor);
            return 1;
        },
        0x02E0 => { // WM_DPICHANGED
            self.scale = scaleOf(@as(u16, @truncate(wparam)));
            const rect: *const Rect = @ptrFromInt(@as(usize, @bitCast(lparam)));
            _ = SetWindowPos(self.window, null, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, 0x0014);
            _ = InvalidateRect(self.window, null, 0);
            return 0;
        },
        0x0005 => blk: { // WM_SIZE
            if (wparam == 1) return 0; // Minimized.
            break :blk .{ .resize = .{ .width = @as(u16, @bitCast(low(lparam))), .height = @as(u16, @bitCast(high(lparam))), .scale_factor = self.scale } };
        },
        0x0007, 0x0008 => .{ .focus_changed = .{ .focused = id == 0x0007 } }, // WM_SETFOCUS, WM_KILLFOCUS
        0x0200 => .{ .pointer_move = .{ .x = logical(self, low(lparam)), .y = logical(self, high(lparam)) } }, // WM_MOUSEMOVE
        0x0201, 0x0204, 0x0207 => blk: { // Left, right and middle button down
            _ = SetCapture(self.window);
            break :blk .{ .pointer_down = .{ .x = logical(self, low(lparam)), .y = logical(self, high(lparam)), .button = button(id - 0x0201) } };
        },
        0x0202, 0x0205, 0x0208 => blk: {
            if (wparam & 0x13 == 0) _ = ReleaseCapture();
            break :blk .{ .pointer_up = .{ .x = logical(self, low(lparam)), .y = logical(self, high(lparam)), .button = button(id - 0x0202) } };
        },
        0x020A, 0x020E => blk: { // WM_MOUSEWHEEL, WM_MOUSEHWHEEL
            const turn = @as(f32, @floatFromInt(high(@bitCast(wparam)))) / 120 * notch;
            const vertical = id == 0x020A;
            break :blk .{ .scroll_wheel = .{ .node_id = 0, .dx = if (vertical) 0 else turn, .dy = if (vertical) -turn else 0, .vx = 0, .vy = 0 } };
        },
        0x0100 => { // WM_KEYDOWN
            const code = keyCode(wparam);
            const mods = modifiers();
            const text: []u8 = if (code == .v and mods == platform.MOD_CTRL) paste(self) else &.{};
            defer self.gpa.free(text);
            self.consumed = self.surface.key(code, mods, text);
            settle(self);
            return 0;
        },
        0x0102 => { // WM_CHAR, one UTF-16 unit
            var text: [4]u8 = undefined;
            const len = shell.encodeUtf16CodeunitToUtf8(@truncate(wparam), &self.high, &text);
            if (len != 0 and text[0] >= ' ' and text[0] != 0x7f) self.surface.event(.{ .text_input = text[0..len] });
            settle(self);
            return 0;
        },
        0x0113 => { // WM_TIMER
            settle(self);
            return 0;
        },
        0x0010 => .close_requested, // WM_CLOSE
        else => return null,
    };
    self.surface.event(ev);
    settle(self);
    return 0;
}

fn logical(self: *const Host, value: i16) f32 {
    return @as(f32, @floatFromInt(value)) / self.scale;
}

/// Buttons as browsers number them: left, middle, right.
fn button(offset: u32) u8 {
    return switch (offset) {
        0 => 0,
        3 => 2,
        else => 1,
    };
}

fn modifiers() u8 {
    var mods: u8 = 0;
    for ([_]struct { i32, u8 }{ .{ 0x10, platform.MOD_SHIFT }, .{ 0x11, platform.MOD_CTRL }, .{ 0x12, platform.MOD_ALT } }) |pair| {
        if (GetKeyState(pair[0]) < 0) mods |= pair[1];
    }
    return mods;
}

fn keyCode(vk: usize) keymap.KeyCode {
    return switch (vk) {
        'A'...'Z' => @fromBackingInt(@as(u16, @intCast(vk - 'A')) + @backingInt(keymap.KeyCode.a)),
        '0'...'9' => @fromBackingInt(@as(u16, @intCast(vk - '0')) + @backingInt(keymap.KeyCode.digit_0)),
        0x70...0x7B => @fromBackingInt(@as(u16, @intCast(vk - 0x70)) + @backingInt(keymap.KeyCode.f1)),
        0x08 => .backspace,
        0x09 => .tab,
        0x0D => .enter,
        0x1B => .escape,
        0x20 => .space,
        0x21 => .page_up,
        0x22 => .page_down,
        0x23 => .end,
        0x24 => .home,
        0x25 => .arrow_left,
        0x26 => .arrow_up,
        0x27 => .arrow_right,
        0x28 => .arrow_down,
        0x2E => .delete,
        0xBC => .comma,
        0xBE => .period,
        0xBF => .slash,
        else => .none,
    };
}

/// Carry out what the surface asked for and schedule the next frame and timer.
fn settle(self: *Host) void {
    var close = false;
    for (self.surface.drain()) |action| switch (action) {
        .set_title => |text| {
            var buffer: [256]u16 = undefined;
            _ = SetWindowTextW(self.window, wide(text, &buffer));
        },
        .set_clipboard => |text| copy(self, text) catch |err| std.log.scoped(.burin_host).warn("cannot copy: {t}", .{err}),
        .set_cursor => |shape| {
            self.cursor = LoadCursorW(null, shape.win32ResourceId());
            _ = SetCursor(self.cursor);
        },
        .close_window => close = true,
        else => {},
    };
    if (self.surface.takeUrl()) |url| open(self, url) catch |err| std.log.scoped(.burin_host).warn("cannot open {s}: {t}", .{ url, err });
    if (self.surface.wakeAfter()) |ms| _ = SetTimer(self.window, timer_id, @max(ms, 10), null) else _ = KillTimer(self.window, timer_id);
    if (close or self.surface.fault != null) {
        _ = DestroyWindow(self.window);
    } else if (self.surface.dirty) _ = InvalidateRect(self.window, null, 0);
}

fn paint(self: *Host) void {
    var info: Paint = undefined;
    const dc = BeginPaint(self.window, &info) orelse return;
    defer _ = EndPaint(self.window, &info);
    var rect: Rect = .{};
    _ = GetClientRect(self.window, &rect);
    if (rect.right <= 0 or rect.bottom <= 0) return;
    const pixels = self.surface.frame(@intCast(rect.right), @intCast(rect.bottom), self.scale) orelse return;
    const w, const h = self.surface.size;
    const bitmap: Bitmap = .{ .width = @intCast(w), .height = -@as(i32, @intCast(h)) };
    _ = SetDIBitsToDevice(dc, 0, 0, w, h, 0, 0, 0, h, pixels.ptr, &bitmap, 0);
}

fn open(self: *Host, url: []const u8) !void {
    const target = try std.unicode.utf8ToUtf16LeAllocZ(self.gpa, url);
    defer self.gpa.free(target);
    if (ShellExecuteW(self.window, std.unicode.utf8ToUtf16LeStringLiteral("open"), target, null, null, 5) <= 32) return error.NoBrowser;
}

fn copy(self: *Host, text: []const u8) !void {
    // UTF-16 never needs more units than UTF-8 needs bytes.
    const memory = GlobalAlloc(0x0002, (text.len + 1) * 2) orelse return error.OutOfMemory;
    {
        errdefer _ = GlobalFree(memory);
        const bytes = GlobalLock(memory) orelse return error.OutOfMemory;
        const units = @as([*]u16, @ptrCast(bytes))[0 .. text.len + 1];
        units[shell.decodeUtf8ToUtf16Slice(text, units)] = 0;
        _ = GlobalUnlock(memory);
        if (OpenClipboard(self.window) == 0) return error.ClipboardBusy;
        defer _ = CloseClipboard();
        _ = EmptyClipboard();
        // The clipboard owns the memory from here.
        if (SetClipboardData(cf_unicodetext, memory) == null) return error.ClipboardBusy;
    }
}

/// Clipboard text as UTF-8, or an empty slice.
fn paste(self: *Host) []u8 {
    if (OpenClipboard(self.window) == 0) return &.{};
    defer _ = CloseClipboard();
    const memory = GetClipboardData(cf_unicodetext) orelse return &.{};
    const bytes = GlobalLock(memory) orelse return &.{};
    defer _ = GlobalUnlock(memory);
    const units = @as([*]const u16, @ptrCast(bytes))[0 .. GlobalSize(memory) / 2];
    const text = std.mem.sliceTo(units, 0);
    return std.unicode.utf16LeToUtf8Alloc(self.gpa, text) catch &.{};
}
