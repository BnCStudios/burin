//! The benchmark table as Burin DOM patches (`burin.wasm_bridge.WasmDomBridge`).
//!
//! The six buttons and the empty table are static HTML with node ids. Everything below the table
//! is made by patches, which `burin_dom.mjs` hands to Burin's `BurinDomHost`.
//!
//! Patches can insert, remove and reparent a node but not move it among its siblings. Rows
//! therefore live in slots, one for each place in the table, and swapping two rows makes them
//! change slots. That keeps the elements of both. Patches cannot set a class either, so the
//! selected row is the one whose label button is pressed (`aria-pressed`), which CSS styles.

const std = @import("std");
const builtin = @import("builtin");
const burin = @import("burin");
const labels = @import("labels");
const variant = std.meta.stringToEnum(labels.Variant, @import("options").variant_name).?;
const Allocator = std.mem.Allocator;

/// Node ids of the static page.
pub const Static = enum(u32) {
    run = 1,
    runlots,
    add,
    update,
    clear,
    swaprows,
    table,
    /// Made by a patch with the first row, so that removing it alone clears the table.
    body,
};

/// The low bits of the ids in a row. The rest is the key of the row or of its slot.
const Part = enum(u4) { row, id, label_cell, label, remove_cell, remove, remove_icon, filler, slot };
const part_count = @typeInfo(Part).@"enum".field_names.len;

fn node(key: u32, part: Part) u32 {
    return key * 16 + @backingInt(part);
}

const Row = struct { key: u32, slot: u32, label: labels.Text };

pub const capacity = 4096;

pub const App = struct {
    dom: *burin.wasm_bridge.WasmDomBridge(capacity),
    random: labels.Random = .{},
    next_key: u32 = 1,
    selected: u32 = 0,
    has_body: bool = false,
    rows: std.ArrayList(Row) = .empty,
    /// Rows from here on are not in the page yet. They may need more than one batch.
    unsent: usize = 0,

    pub fn init(self: *App) void {
        self.dom.reset();
    }

    pub fn click(self: *App, gpa: Allocator, id: u32) Allocator.Error!void {
        if (id < 16) return switch (std.enums.fromInt(Static, id) orelse return) {
            .run => self.replace(gpa, 1000),
            .runlots => self.replace(gpa, 10_000),
            .add => self.append(gpa, 1000),
            .update => self.update(gpa),
            .clear => self.clear(gpa),
            .swaprows => self.swap(),
            .table, .body => {},
        };
        const key = id / 16;
        switch (std.enums.fromInt(Part, id % 16) orelse return) {
            .label => self.select(key),
            .remove, .remove_icon => self.remove(gpa, key),
            else => {},
        }
    }

    fn replace(self: *App, gpa: Allocator, count: u32) Allocator.Error!void {
        self.clear(gpa);
        try self.append(gpa, count);
    }

    fn append(self: *App, gpa: Allocator, count: u32) Allocator.Error!void {
        try self.rows.ensureUnusedCapacity(gpa, count);
        for (0..count) |_| {
            self.rows.appendAssumeCapacity(.{ .key = self.next_key, .slot = self.next_key, .label = try .draw(gpa, &self.random, variant) });
            self.next_key += 1;
        }
    }

    fn clear(self: *App, gpa: Allocator) void {
        for (self.rows.items) |*row| row.label.deinit(gpa);
        self.rows.clearRetainingCapacity();
        self.unsent = 0;
        if (self.has_body) self.queue(self.dom.removeNode(@backingInt(Static.body), 0));
        self.has_body = false;
    }

    fn update(self: *App, gpa: Allocator) Allocator.Error!void {
        var i: usize = 0;
        while (i < self.rows.items.len) : (i += 10) {
            const row = &self.rows.items[i];
            try row.label.update(gpa);
            self.queue(self.dom.setText(node(row.key, .label), 0, .button, row.label.bytes));
        }
    }

    fn swap(self: *App) void {
        const rows = self.rows.items;
        if (rows.len < 999) return;
        const a = &rows[1];
        const b = &rows[998];
        std.mem.swap(Row, a, b);
        std.mem.swap(u32, &a.slot, &b.slot);
        for ([_]*Row{ a, b }) |row| self.queue(self.dom.insertNode(node(row.key, .row), node(row.slot, .slot), 0, .container, 0, @splat(0), ""));
    }

    fn select(self: *App, key: u32) void {
        if (self.selected == key) return;
        if (self.find(self.selected) != null) self.queue(self.dom.setChecked(node(self.selected, .label), 0, .button, false));
        self.queue(self.dom.setChecked(node(key, .label), 0, .button, true));
        self.selected = key;
    }

    fn remove(self: *App, gpa: Allocator, key: u32) void {
        const place = self.find(key) orelse return;
        var row = self.rows.orderedRemove(place);
        defer row.label.deinit(gpa);
        self.unsent -= 1;
        self.queue(self.dom.removeNode(node(row.slot, .slot), 0));
    }

    fn find(self: *const App, key: u32) ?usize {
        return for (self.rows.items, 0..) |row, i| {
            if (row.key == key) break i;
        } else null;
    }

    /// No click needs more patches than fit, apart from rows that are inserted, which wait.
    fn queue(_: *App, was_queued: bool) void {
        if (!was_queued) @trap();
    }

    /// Fills the next batch and returns its length in bytes, which is 0 when the page is current.
    pub fn drain(self: *App) u32 {
        const rows = self.rows.items;
        if (rows.len > 0 and !self.has_body) {
            self.insert(@backingInt(Static.body), @backingInt(Static.table), .container, "");
            self.has_body = true;
        }
        while (self.unsent < rows.len and capacity - self.dom.patches.len() >= part_count) : (self.unsent += 1) self.insertRow(rows[self.unsent]);
        return self.dom.drain();
    }

    fn insert(self: *App, id: u32, parent: u32, role: anytype, text: []const u8) void {
        self.queue(self.dom.insertNode(id, parent, 0, role, 0, @splat(0), text));
    }

    fn insertRow(self: *App, row: Row) void {
        var buf: [10]u8 = undefined;
        const key = row.key;
        self.insert(node(row.slot, .slot), @backingInt(Static.body), .container, "");
        self.insert(node(key, .row), node(row.slot, .slot), .container, "");
        self.insert(node(key, .id), node(key, .row), .text, std.fmt.bufPrint(&buf, "{d}", .{key}) catch unreachable);
        self.insert(node(key, .label_cell), node(key, .row), .container, "");
        self.insert(node(key, .label), node(key, .label_cell), .button, row.label.bytes);
        self.insert(node(key, .remove_cell), node(key, .row), .container, "");
        self.insert(node(key, .remove), node(key, .remove_cell), .button, "");
        self.insert(node(key, .remove_icon), node(key, .remove), .badge, "\u{d7}");
        self.insert(node(key, .filler), node(key, .row), .container, "");
    }
};

const exports = struct {
    /// Undefined until `init`, and apart from everything that has a value. Otherwise the module
    /// has a megabyte of zeros in it.
    var dom: burin.wasm_bridge.WasmDomBridge(capacity) = undefined;
    var app: App = .{ .dom = &dom };

    fn init() callconv(.c) void {
        app.init();
    }
    fn click(id: u32) callconv(.c) void {
        app.click(std.heap.wasm_allocator, id) catch @trap();
    }
    fn drain() callconv(.c) u32 {
        return app.drain();
    }
    fn patches() callconv(.c) [*]const u8 {
        return app.dom.patchBufPtr();
    }
};

comptime {
    if (builtin.cpu.arch == .wasm32) {
        @export(&exports.init, .{ .name = "init" });
        @export(&exports.click, .{ .name = "click" });
        @export(&exports.drain, .{ .name = "drain" });
        @export(&exports.patches, .{ .name = "patches" });
    }
}
