//! Whether a canvas shows the rows that its app says it has.
//!
//! The app answers from its own memory, which is right even if it draws nothing. This looks at the
//! pixels between the header and the scrollbar, because both of those change along with the rows.
//! It does not read the text. It sees whether each row has some, whether rows differ in it exactly
//! when their labels differ, which rows look selected, and which rows an action changed.

const std = @import("std");
const labels = @import("labels.zig");
const Model = @import("model.zig").Model;
const Allocator = std.mem.Allocator;

pub const Box = struct {
    x: f64,
    y: f64,
    w: f64,
    h: f64,

    fn has(self: Box, other: Box) bool {
        return other.w >= 1 and other.h >= 1 and other.x >= self.x and other.y >= self.y and
            other.x + other.w <= self.x + self.w and other.y + other.h <= self.y + self.h;
    }
};

/// Where the app draws its list, in pixels of the picture.
pub const List = struct {
    /// From the header to the lower end of the page, without the scrollbar.
    view: Box,
    /// The labels of the rows that are wholly in view, from the first row.
    labels: []const Box,

    /// The whole width of a row.
    fn row(self: List, index: usize) Box {
        const label = self.labels[index];
        return .{ .x = self.view.x, .y = label.y, .w = self.view.w, .h = label.h };
    }

    /// What is left of the label, which is the id.
    fn id(self: List, index: usize) Box {
        const label = self.labels[index];
        return .{ .x = self.view.x, .y = label.y, .w = label.x - self.view.x, .h = label.h };
    }
};

/// What a row in view has to show.
pub const Shown = struct {
    id: u32,
    label: labels.Label,
    is_selected: bool,

    /// The first rows of the model, as many as could be in view.
    pub fn of(arena: Allocator, model: *const Model) Allocator.Error![]const Shown {
        const rows = model.rows.items[0..@min(model.rows.items.len, 100)];
        const out = try arena.alloc(Shown, rows.len);
        for (out, rows) |*one, row| one.* = .{ .id = row.id, .label = row.label, .is_selected = model.selected == row.id };
        return out;
    }
};

/// Rows are counted from 1.
pub const Fault = union(enum) {
    /// The app puts rows outside the list, or shows fewer than fit.
    layout,
    not_empty,
    no_text: usize,
    same_text: [2]usize,
    other_text: [2]usize,
    not_selected: usize,
    looks_selected: usize,
    unchanged: usize,
    changed: usize,

    pub fn format(self: Fault, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .layout => try w.writeAll("the rows in view are not where they belong"),
            .not_empty => try w.writeAll("the list has no rows but shows something"),
            .no_text => |row| try w.print("row {d} shows no id or no label", .{row}),
            .same_text => |rows| try w.print("rows {d} and {d} look the same but are not", .{ rows[0], rows[1] }),
            .other_text => |rows| try w.print("rows {d} and {d} have the same label but do not look so", .{ rows[0], rows[1] }),
            .not_selected => |row| try w.print("row {d} does not look selected", .{row}),
            .looks_selected => |row| try w.print("row {d} looks selected or has another colour", .{row}),
            .unchanged => |row| try w.print("row {d} should look different after the action", .{row}),
            .changed => |row| try w.print("row {d} should look as before the action", .{row}),
        }
    }
};

/// What is wrong in one picture, or null. A picture has `width`, `height` and `at(x, y)`.
pub fn check(picture: anytype, list: List, rows: []const Shown) ?Fault {
    const page: Box = .{ .x = 0, .y = 0, .w = @floatFromInt(picture.width), .h = @floatFromInt(picture.height) };
    if (!page.has(list.view) or list.labels.len > rows.len) return .layout;
    if (rows.len == 0) return if (hasInk(picture, list.view)) .not_empty else null;
    if (list.labels.len == 0) return .layout;
    const fit: usize = @intFromFloat(@floor(list.view.h / list.labels[0].h));
    if (list.labels.len != @min(fit, rows.len)) return .layout;
    var top = list.view.y;
    for (list.labels) |label| {
        if (!list.view.has(label) or label.x < list.view.x + 1 or label.y < top) return .layout;
        top = label.y + label.h;
    }

    const shown = rows[0..list.labels.len];
    for (0..shown.len) |i| {
        if (!hasInk(picture, list.id(i)) or !hasInk(picture, list.labels[i])) return .{ .no_text = i + 1 };
    }
    for (shown, 0..) |row, i| for (shown[0..i], 0..) |other, j| {
        const pair: [2]usize = .{ j + 1, i + 1 };
        const is_filled_alike = std.meta.eql(corner(picture, list.row(i)), corner(picture, list.row(j)));
        if (row.is_selected != other.is_selected) {
            if (is_filled_alike) return .{ .not_selected = if (row.is_selected) i + 1 else j + 1 };
        } else if (i % 2 == j % 2 and !is_filled_alike) return .{ .looks_selected = i + 1 };

        if (looksAlike(picture, list.id(i), list.id(j))) return .{ .same_text = pair };
        const is_alike = looksAlike(picture, list.labels[i], list.labels[j]);
        if (!std.meta.eql(row.label, other.label)) {
            if (is_alike) return .{ .same_text = pair };
        } else if (is_filled_alike and !is_alike) {
            // On another background the edges of the letters may round to another colour.
            return .{ .other_text = pair };
        }
    };
    return null;
}

/// Whether exactly the rows that are different now look different, or null if so.
pub fn compare(before: anytype, after: anytype, list_before: List, list_after: List, was: []const Shown, is: []const Shown) ?Fault {
    const list = if (list_before.labels.len > list_after.labels.len) list_before else list_after;
    for (0..list.labels.len) |i| {
        const old: ?Shown = if (i < was.len) was[i] else null;
        const new: ?Shown = if (i < is.len) is[i] else null;
        const looks_changed = differs(before, after, list.row(i));
        if (std.meta.eql(old, new)) {
            if (looks_changed) return .{ .changed = i + 1 };
        } else if (!looks_changed) return .{ .unchanged = i + 1 };
    }
    return null;
}

const Range = struct { left: usize, top: usize, right: usize, bottom: usize };

/// The pixels that are wholly in a box.
fn pixels(box: Box) Range {
    return .{ .left = @intFromFloat(@ceil(box.x)), .top = @intFromFloat(@ceil(box.y)), .right = @intFromFloat(@floor(box.x + box.w)), .bottom = @intFromFloat(@floor(box.y + box.h)) };
}

/// No text reaches the corner of a box, so this is its background.
fn corner(picture: anytype, box: Box) [3]u8 {
    const range = pixels(box);
    return picture.at(range.left, range.top);
}

fn hasInk(picture: anytype, box: Box) bool {
    const range = pixels(box);
    const background = corner(picture, box);
    for (range.top..range.bottom) |y| for (range.left..range.right) |x| {
        if (!std.meta.eql(picture.at(x, y), background)) return true;
    };
    return false;
}

/// Whether two boxes of the same size have ink in the same places.
fn looksAlike(picture: anytype, a: Box, b: Box) bool {
    const one = pixels(a);
    const other = pixels(b);
    const paper = [2][3]u8{ corner(picture, a), corner(picture, b) };
    for (0..@min(one.bottom - one.top, other.bottom - other.top)) |y| for (0..@min(one.right - one.left, other.right - other.left)) |x| {
        const is_ink = !std.meta.eql(picture.at(one.left + x, one.top + y), paper[0]);
        if (is_ink == std.meta.eql(picture.at(other.left + x, other.top + y), paper[1])) return false;
    };
    return true;
}

fn differs(a: anytype, b: anytype, box: Box) bool {
    const range = pixels(box);
    if (@min(a.width, b.width) < range.right or @min(a.height, b.height) < range.bottom) return true;
    for (range.top..range.bottom) |y| for (range.left..range.right) |x| {
        if (!std.meta.eql(a.at(x, y), b.at(x, y))) return true;
    };
    return false;
}

const testing = std.testing;

const header = 20;
const row_height = 10;

/// A page of 80 x 60 pixels with a header, four rows and a scrollbar.
const Drawing = struct {
    width: u32 = 80,
    height: u32 = 60,
    dots: [60][80][3]u8 = @splat(@splat(@splat(255))),

    pub fn at(self: *const Drawing, x: usize, y: usize) [3]u8 {
        return self.dots[y][x];
    }

    /// Ink that depends on every bit of a number.
    fn write(self: *Drawing, x: usize, y: usize, number: u32) void {
        self.dots[y][x] = @splat(1);
        for (0..20) |bit| if (number >> @intCast(bit) & 1 != 0) {
            self.dots[y + 1 + bit / 10][x + bit % 10] = @splat(1);
        };
    }

    fn row(self: *Drawing, index: usize, shown: Shown) void {
        const top = header + index * row_height;
        for (self.dots[top..][0..row_height]) |*line| @memset(line[0..72], if (shown.is_selected) .{ 200, 0, 0 } else if (index % 2 == 0) @splat(240) else @splat(250));
        self.write(4, top + 3, shown.id);
        const label = shown.label;
        self.write(24, top + 3, @as(u32, label.adjective) + 25 * (@as(u32, label.colour) + 11 * (@as(u32, label.noun) + 13 * @as(u32, label.updates))));
    }

    /// `count` is in the header, and the scrollbar depends on it.
    fn of(rows: []const Shown, count: u32) Drawing {
        var self: Drawing = .{};
        self.write(4, 4, count);
        self.write(68, 4, count);
        for (rows, 0..) |shown, i| if (i < 4) self.row(i, shown);
        if (count > 4) for (header..header + @max(1, 160 / count)) |y| {
            self.dots[y][74] = @splat(100);
        };
        return self;
    }
};

const all_labels = blk: {
    var boxes: [4]Box = undefined;
    for (&boxes, 0..) |*box, i| box.* = .{ .x = 20, .y = header + i * row_height, .w = 30, .h = row_height };
    break :blk boxes;
};

fn listOf(count: usize) List {
    return .{ .view = .{ .x = 0, .y = header, .w = 72, .h = 40 }, .labels = all_labels[0..@min(count, 4)] };
}

fn testRows(model: *Model, arena: Allocator, action: @import("model.zig").Action) ![]const Shown {
    try model.apply(arena, action);
    return Shown.of(arena, model);
}

test "a list that shows its rows passes every step" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    var was: []const Shown = &.{};
    var before: Drawing = .of(was, 0);
    try testing.expectEqual(null, check(&before, listOf(0), was));
    for ([_]@import("model.zig").Action{
        .{ .button = .run },      .{ .select = 2 },    .{ .select = 4 },      .{ .button = .update }, .{ .remove = 3 },
        .{ .button = .swaprows }, .{ .button = .add }, .{ .button = .clear },
    }) |action| {
        const is = try testRows(&model, arena, action);
        const after: Drawing = .of(is, @intCast(model.rows.items.len));
        try testing.expectEqual(null, check(&after, listOf(is.len), is));
        try testing.expectEqual(null, compare(&before, &after, listOf(was.len), listOf(is.len), was, is));
        was = is;
        before = after;
    }
}

test "a header and a scrollbar that change do not stand in for rows" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    const rows = try testRows(&model, arena, .{ .button = .run });
    const empty: Drawing = .of(&.{}, 0);
    // The count is right, and nothing is drawn below it.
    const broken: Drawing = .of(&.{}, 1000);
    try testing.expectEqualDeep(Fault{ .no_text = 1 }, check(&broken, listOf(4), rows));
    try testing.expectEqualDeep(Fault{ .unchanged = 1 }, compare(&empty, &broken, listOf(0), listOf(4), &.{}, rows));
    // Rows that stay after they were cleared.
    const full: Drawing = .of(rows, 0);
    try testing.expectEqualDeep(Fault.not_empty, check(&full, listOf(0), &.{}));
    try testing.expectEqualDeep(Fault{ .unchanged = 1 }, compare(&full, &full, listOf(4), listOf(0), rows, &.{}));
}

test "labels and the selection have to be in the picture" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    _ = try testRows(&model, arena, .{ .button = .run });
    const rows = try testRows(&model, arena, .{ .select = 2 });
    const good: Drawing = .of(rows, 1000);
    try testing.expectEqual(null, check(&good, listOf(4), rows));

    const Case = struct { row: usize, wrong: Shown, fault: Fault };
    var unselected = rows[1];
    unselected.is_selected = false;
    var selected = rows[2];
    selected.is_selected = true;
    var copied = rows[3];
    copied.label = rows[1].label;
    for ([_]Case{
        .{ .row = 1, .wrong = unselected, .fault = .{ .not_selected = 2 } },
        .{ .row = 2, .wrong = selected, .fault = .{ .looks_selected = 3 } },
        .{ .row = 3, .wrong = copied, .fault = .{ .same_text = .{ 2, 4 } } },
    }) |case| {
        var picture = good;
        picture.row(case.row, case.wrong);
        try testing.expectEqualDeep(case.fault, check(&picture, listOf(4), rows));
        // It should look like before, and does not.
        try testing.expectEqualDeep(Fault{ .changed = case.row + 1 }, compare(&good, &picture, listOf(4), listOf(4), rows, rows));
    }
    // Nobody is selected, but a row looks so.
    const plain = try arena.dupe(Shown, rows);
    plain[1].is_selected = false;
    try testing.expectEqualDeep(Fault{ .looks_selected = 4 }, check(&good, listOf(4), plain));
    // The same label twice has to look the same twice.
    const twins = try arena.dupe(Shown, plain);
    twins[2].label = twins[0].label;
    var twin: Drawing = .of(twins, 1000);
    try testing.expectEqual(null, check(&twin, listOf(4), twins));
    twin.row(2, plain[2]);
    try testing.expectEqualDeep(Fault{ .other_text = .{ 1, 3 } }, check(&twin, listOf(4), twins));
}

test "rows outside the list, or too few of them, are refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    const rows = try testRows(&model, arena, .{ .button = .run });
    const picture: Drawing = .of(rows, 1000);
    try testing.expectEqualDeep(Fault.layout, check(&picture, listOf(3), rows));
    try testing.expectEqualDeep(Fault.layout, check(&picture, listOf(0), rows));
    try testing.expectEqualDeep(Fault.layout, check(&picture, listOf(4), &.{}));
    var moved = all_labels;
    moved[0].y = 2;
    try testing.expectEqualDeep(Fault.layout, check(&picture, .{ .view = listOf(4).view, .labels = &moved }, rows));
    var beyond = listOf(4);
    beyond.view.h = 41;
    try testing.expectEqualDeep(Fault.layout, check(&picture, beyond, rows));
}
