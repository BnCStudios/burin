//! The benchmark table drawn by Burin on a canvas, with its unchanged `burin_app.mjs` host.
//!
//! Only the rows in view are drawn, so this does not do the work that the other targets do.
//! There is no element, no text to select and no accessibility tree for any row.
//!
//! The `burin_*` exports are the contract of `hosts/web/README.md`. The `bench_*` ones say what
//! the app shows and where, because the benchmark has no DOM to read that from.

const std = @import("std");
const builtin = @import("builtin");
const burin = @import("burin");
const labels = @import("labels");
const variant = std.meta.stringToEnum(labels.Variant, @import("options").variant_name).?;
const Allocator = std.mem.Allocator;

const header_height = 150;
const row_height = 37;
const scrollbar_width = 8;
const text_size = 14;
const text_height = text_size + 2;
const text_top = @divTrunc(row_height - text_size, 2);
/// No text comes this close to the upper or the lower end of a row.
const text_margin = @min(text_top, row_height - text_top - text_height);
const button_names = [_][]const u8{ "Create 1,000 rows", "Create 10,000 rows", "Append 1,000 rows", "Update every 10th row", "Clear", "Swap Rows" };
const Button = enum(u32) { run = 1, runlots, add, update, clear, swaprows };

const Row = struct { key: u32, label: labels.Text };
const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

/// Ids to hit: a button, or for each row its label and its cross.
fn labelNode(key: u32) u32 {
    return 16 + key * 2;
}
fn removeNode(key: u32) u32 {
    return 16 + key * 2 + 1;
}

pub const App = struct {
    bridge: *burin.wasm_bridge.WasmHostBridge(4096),
    list: burin.virtual_list.UniformVirtualViewport = .{ .row_height = row_height, .overscan_items = 0 },
    random: labels.Random = .{},
    next_key: u32 = 1,
    selected: u32 = 0,
    rows: std.ArrayList(Row) = .empty,

    fn listHeight(self: *const App) f32 {
        return @max(0, @as(f32, @floatFromInt(self.bridge.height)) - header_height);
    }

    fn buttonRect(self: *const App, button: Button) Rect {
        const half = @as(f32, @floatFromInt(self.bridge.width)) / 2;
        const index = @backingInt(button) - 1;
        const w = (half - 40) / 2;
        return .{ .x = half + @as(f32, @floatFromInt(index % 2)) * (w + 10), .y = 15 + @as(f32, @floatFromInt(index / 2)) * 42, .w = w, .h = 34 };
    }

    fn rowTop(self: *const App, index: u32) f32 {
        return header_height + @as(f32, @floatCast(self.list.offsetOf(index) - self.list.scroll_y));
    }

    fn labelRect(self: *const App, index: u32) Rect {
        const width: f32 = @floatFromInt(self.bridge.width);
        return .{ .x = width * 0.1, .y = self.rowTop(index), .w = width * 0.3, .h = row_height };
    }

    fn removeRect(self: *const App, index: u32) Rect {
        const width: f32 = @floatFromInt(self.bridge.width);
        return .{ .x = width * 0.42, .y = self.rowTop(index), .w = 40, .h = row_height };
    }

    /// Where to click for a button, or for the label or the cross of the row at `index`. Kind 3 is
    /// the part of the page that has rows, without the scrollbar. The height of kind 4 is what is
    /// free of text at either end of a row.
    pub fn target(self: *const App, kind: u32, index: u32) ?Rect {
        const rect = switch (kind) {
            0 => self.buttonRect(std.enums.fromInt(Button, index) orelse return null),
            1 => if (index < self.rows.items.len) self.labelRect(index) else return null,
            2 => if (index < self.rows.items.len) self.removeRect(index) else return null,
            3 => Rect{ .x = 0, .y = header_height, .w = @as(f32, @floatFromInt(self.bridge.width)) - scrollbar_width, .h = self.listHeight() },
            4 => Rect{ .x = 0, .y = 0, .w = 0, .h = text_margin },
            else => return null,
        };
        return if (rect.y + rect.h <= @as(f32, @floatFromInt(self.bridge.height))) rect else null;
    }

    pub fn click(self: *App, gpa: Allocator, id: u32) Allocator.Error!void {
        if (id < 16) {
            switch (std.enums.fromInt(Button, id) orelse return) {
                .run => {
                    self.clear(gpa);
                    try self.append(gpa, 1000);
                },
                .runlots => {
                    self.clear(gpa);
                    try self.append(gpa, 10_000);
                },
                .add => try self.append(gpa, 1000),
                .update => {
                    var i: usize = 0;
                    while (i < self.rows.items.len) : (i += 10) try self.rows.items[i].label.update(gpa);
                },
                .clear => self.clear(gpa),
                .swaprows => if (self.rows.items.len > 998) std.mem.swap(Row, &self.rows.items[1], &self.rows.items[998]),
            }
        } else {
            const key = (id - 16) / 2;
            const place = for (self.rows.items, 0..) |row, i| {
                if (row.key == key) break i;
            } else return;
            if (id % 2 == 0) {
                self.selected = key;
            } else {
                var row = self.rows.orderedRemove(place);
                row.label.deinit(gpa);
            }
        }
        self.list.item_count = @intCast(self.rows.items.len);
        self.list.scrollBy(0, self.listHeight());
    }

    fn clear(self: *App, gpa: Allocator) void {
        for (self.rows.items) |*row| row.label.deinit(gpa);
        self.rows.clearRetainingCapacity();
    }

    fn append(self: *App, gpa: Allocator, count: u32) Allocator.Error!void {
        try self.rows.ensureUnusedCapacity(gpa, count);
        for (0..count) |_| {
            self.rows.appendAssumeCapacity(.{ .key = self.next_key, .label = try .draw(gpa, &self.random, variant) });
            self.next_key += 1;
        }
    }

    pub fn draw(self: *App, atlas: *burin.atlas.GlyphAtlas) !void {
        const theme = burin.theme.resolve(false);
        const none: burin.theme.Color = @splat(0);
        const width: f32 = @floatFromInt(self.bridge.width);
        const height: f32 = @floatFromInt(self.bridge.height);
        var ui = self.bridge.beginFrame(theme, atlas);
        try ui.rect(0, 0, width, height, theme.bg, none, 0, 0);

        var buf: [16]u8 = undefined;
        ui.pushClip(.{ 0, header_height, width, self.listHeight() });
        var index: u32 = self.list.indexAtY(self.list.scroll_y) orelse 0;
        while (index < self.rows.items.len) : (index += 1) {
            const y = self.rowTop(index);
            if (y >= height) break;
            const row = self.rows.items[index];
            const fill = if (row.key == self.selected) theme.danger else if (index % 2 == 0) theme.surface_elevated else theme.surface;
            const text_y = y + text_top;
            try ui.rect(0, y, width, row_height, fill, none, 0, 0);
            try ui.emitText(std.fmt.bufPrint(&buf, "{d}", .{row.key}) catch unreachable, 20, text_y, text_size, theme.text_primary, null);
            const label = self.labelRect(index);
            try ui.rectId(label.x, label.y, label.w, label.h, none, none, 0, 0, labelNode(row.key));
            try ui.textBox(label.x, text_y, label.w, text_height, row.label.bytes, text_size, theme.accent, .ellipsis, 0);
            const cross = self.removeRect(index);
            try ui.rectId(cross.x, cross.y, cross.w, cross.h, none, none, 0, 0, removeNode(row.key));
            try ui.emitText("x", cross.x + 16, text_y, text_size, theme.text_muted, null);
        }
        // The thumb and the count are all that shows of rows outside the view.
        const total: f32 = @floatCast(self.list.totalHeight());
        if (total > self.listHeight()) {
            const shown = self.listHeight() / total;
            const at: f32 = @floatCast(self.list.scroll_y);
            try ui.rect(width - scrollbar_width, header_height + at * shown, 6, @max(12, self.listHeight() * shown), theme.control_off, none, 0, 3);
        }
        ui.popClip();

        try ui.rect(0, 0, width, header_height, theme.surface, theme.border, 1, 0);
        try ui.emitText("Burin canvas", 20, 40, 28, theme.text_primary, null);
        try ui.emitText(std.fmt.bufPrint(&buf, "{d} rows", .{self.rows.items.len}) catch unreachable, 20, 90, text_size, theme.text_muted, null);
        for (button_names, 1..) |name, id| {
            const r = self.buttonRect(@fromBackingInt(@as(u32, @intCast(id))));
            try ui.button(r.x, r.y, r.w, r.h, name, text_size, theme.accent, none, theme.knob, 4, @intCast(id));
        }
        self.bridge.endFrame(&ui);
    }
};

const exports = struct {
    /// Undefined until `init`, and apart from everything that has a value. Otherwise the module
    /// has half a megabyte of zeros in it.
    var bridge: burin.wasm_bridge.WasmHostBridge(4096) = undefined;
    var app: App = .{ .bridge = &bridge };
    var atlas: burin.atlas.GlyphAtlas = undefined;
    var described: burin.wasm_bridge.AtlasTextureDescriptor = undefined;
    var frames: u32 = 0;
    var rect: [4]f32 = undefined;
    var label: []const u8 = "";

    fn init(width: u32, height: u32) callconv(.c) i32 {
        atlas.initInPlace();
        app.bridge.reset(width, height, 1);
        return 0;
    }
    fn resize(width: f32, height: f32, scale: f32) callconv(.c) void {
        app.bridge.setViewport(&atlas, @round(width), @round(height), scale);
        app.list.scrollBy(0, app.listHeight());
    }
    fn step(_: f32, _: f32, _: u64) callconv(.c) u32 {
        app.draw(&atlas) catch @trap();
        frames +%= 1;
        return app.bridge.instanceCount();
    }
    fn instances() callconv(.c) [*]const u8 {
        return app.bridge.instanceBytesPtr();
    }
    fn atlasPtr() callconv(.c) *const anyopaque {
        described = burin.wasm_bridge.describeGlyphAtlas(&atlas);
        return &described;
    }
    fn cursor() callconv(.c) u32 {
        return @backingInt(app.bridge.active_cursor);
    }
    fn pointerMove(x: f32, y: f32) callconv(.c) void {
        app.bridge.onPointerMove(x, y);
    }
    fn pointerDown(x: f32, y: f32) callconv(.c) void {
        _ = app.bridge.onPointerButton(x, y, 0, true);
    }
    fn pointerUp() callconv(.c) void {
        const id = app.bridge.onPointerButton(app.bridge.pointer_x, app.bridge.pointer_y, 0, false);
        if (id != 0 and id == app.bridge.pressed_node_id) app.click(std.heap.wasm_allocator, id) catch @trap();
        app.bridge.pressed_node_id = 0;
    }
    fn wheel(dy: f32) callconv(.c) void {
        app.list.scrollBy(dy, app.listHeight());
    }

    fn benchFrames() callconv(.c) u32 {
        return frames;
    }
    fn benchCount() callconv(.c) u32 {
        return @intCast(app.rows.items.len);
    }
    fn benchId(index: u32) callconv(.c) u32 {
        return app.rows.items[index].key;
    }
    fn benchSelected() callconv(.c) u32 {
        return app.selected;
    }
    fn benchLabel(index: u32) callconv(.c) u32 {
        label = app.rows.items[index].label.bytes;
        return @intCast(label.len);
    }
    fn benchLabelPtr() callconv(.c) [*]const u8 {
        return label.ptr;
    }
    fn benchTarget(kind: u32, index: u32) callconv(.c) ?*const [4]f32 {
        const found = app.target(kind, index) orelse return null;
        rect = .{ found.x, found.y, found.w, found.h };
        return &rect;
    }
};

comptime {
    if (builtin.cpu.arch == .wasm32) {
        @export(&exports.init, .{ .name = "burin_wasm_init" });
        @export(&exports.resize, .{ .name = "burin_app_resize" });
        @export(&exports.step, .{ .name = "burin_wasm_etch_island_step" });
        @export(&exports.instances, .{ .name = "burin_wasm_etch_island_instances_ptr" });
        @export(&exports.atlasPtr, .{ .name = "burin_app_glyph_atlas_ptr" });
        @export(&exports.cursor, .{ .name = "burin_wasm_cursor_kind" });
        @export(&exports.pointerMove, .{ .name = "burin_wasm_pointer_move" });
        @export(&exports.pointerDown, .{ .name = "burin_wasm_pointer_down" });
        @export(&exports.pointerUp, .{ .name = "burin_wasm_pointer_up" });
        @export(&exports.wheel, .{ .name = "burin_wasm_wheel" });
        @export(&exports.benchFrames, .{ .name = "bench_frames" });
        @export(&exports.benchCount, .{ .name = "bench_count" });
        @export(&exports.benchId, .{ .name = "bench_id" });
        @export(&exports.benchSelected, .{ .name = "bench_selected" });
        @export(&exports.benchLabel, .{ .name = "bench_label" });
        @export(&exports.benchLabelPtr, .{ .name = "bench_label_ptr" });
        @export(&exports.benchTarget, .{ .name = "bench_target" });
    }
}
