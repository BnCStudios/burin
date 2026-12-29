//! Whether a canvas shows the rows that its app says it has.
//!
//! The app answers from its own memory, which is right even if it draws nothing. This looks at the
//! pixels between the header and the scrollbar, because both of those change along with the rows.
//! It does not read the text. It sees whether each row has some, whether rows differ in it exactly
//! when their labels differ, which rows look selected, and whether an action changed exactly the
//! ids, labels and backgrounds that it should.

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
    /// The height at the upper and at the lower end of each row that no text reaches.
    margin: f64,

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
    /// As it is written. Upstream has "brown" twice, so labels of other words can read the same.
    label: []const u8,
    is_selected: bool,

    /// The first rows of the model, as many as could be in view.
    pub fn of(arena: Allocator, model: *const Model) Allocator.Error![]const Shown {
        const rows = model.rows.items[0..@min(model.rows.items.len, 100)];
        const out = try arena.alloc(Shown, rows.len);
        for (out, rows) |*one, row| {
            var buf: [labels.max_len]u8 = undefined;
            one.* = .{ .id = row.id, .label = try arena.dupe(u8, row.label.write(model.variant, &buf)), .is_selected = model.selected == row.id };
        }
        return out;
    }

    fn eql(self: Shown, other: Shown) bool {
        return self.id == other.id and self.is_selected == other.is_selected and std.mem.eql(u8, self.label, other.label);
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
    patchy: usize,
    id_unchanged: usize,
    id_changed: usize,
    label_unchanged: usize,
    label_changed: usize,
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
            .patchy => |row| try w.print("row {d} has more than one background", .{row}),
            .id_unchanged => |row| try w.print("row {d} still shows the id it had before the action", .{row}),
            .id_changed => |row| try w.print("row {d} shows another id than before the action", .{row}),
            .label_unchanged => |row| try w.print("row {d} still shows the label it had before the action", .{row}),
            .label_changed => |row| try w.print("row {d} shows another label than before the action", .{row}),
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

    if (!(list.margin >= 1) or list.margin * 2 >= list.labels[0].h) return .layout;

    const shown = rows[0..list.labels.len];
    for (0..shown.len) |i| if (paper(picture, list, i) == null) return .{ .patchy = i + 1 };
    for (0..shown.len) |i| {
        if (!hasInk(picture, list.id(i)) or !hasInk(picture, list.labels[i])) return .{ .no_text = i + 1 };
    }
    for (shown, 0..) |row, i| for (shown[0..i], 0..) |other, j| {
        const pair: [2]usize = .{ j + 1, i + 1 };
        const is_filled_alike = std.meta.eql(paper(picture, list, i), paper(picture, list, j));
        if (row.is_selected != other.is_selected) {
            if (is_filled_alike) return .{ .not_selected = if (row.is_selected) i + 1 else j + 1 };
        } else if (i % 2 == j % 2 and !is_filled_alike) return .{ .looks_selected = i + 1 };

        if (looksAlike(picture, picture, list.id(i), list.id(j), 0)) return .{ .same_text = pair };
        const is_alike = looksAlike(picture, picture, list.labels[i], list.labels[j], 0);
        if (!std.mem.eql(u8, row.label, other.label)) {
            if (is_alike) return .{ .same_text = pair };
        } else if (is_filled_alike and !is_alike) {
            // On another background the edges of the letters may round to another colour.
            return .{ .other_text = pair };
        }
    };
    return null;
}

/// Whether each row changed where it should, and nowhere else, or null if so. Both pictures have
/// passed `check`.
pub fn compare(before: anytype, after: anytype, list_before: List, list_after: List, was: []const Shown, is: []const Shown) ?Fault {
    const list = if (list_before.labels.len > list_after.labels.len) list_before else list_after;
    for (0..list.labels.len) |i| {
        const looks_changed = differs(before, after, list.row(i));
        if (i >= was.len or i >= is.len) {
            if (looks_changed != (i < was.len or i < is.len)) return .{ .unchanged = i + 1 };
            continue;
        }
        const old = was[i];
        const new = is[i];
        if (old.eql(new)) {
            if (looks_changed) return .{ .changed = i + 1 };
            continue;
        }
        // Something else in the row, such as its cross, does not stand in for what should change.
        const has_same_paper = std.meta.eql(paper(before, list, i), paper(after, list, i));
        if (old.is_selected != new.is_selected) {
            if (has_same_paper) return .{ .unchanged = i + 1 };
        } else if (!has_same_paper) return .{ .changed = i + 1 };
        const faint: u8 = if (has_same_paper) 0 else faint_ink;
        const has_same_id = looksAlike(before, after, list.id(i), list.id(i), faint);
        if (has_same_id != (old.id == new.id)) return if (has_same_id) .{ .id_unchanged = i + 1 } else .{ .id_changed = i + 1 };
        const has_same_label = looksAlike(before, after, list.labels[i], list.labels[i], faint);
        if (has_same_label != std.mem.eql(u8, old.label, new.label)) return if (has_same_label) .{ .label_unchanged = i + 1 } else .{ .label_changed = i + 1 };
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

/// The background of a row, or null if it is not the same in every pixel above and below the text.
fn paper(picture: anytype, list: List, index: usize) ?[3]u8 {
    const row = list.row(index);
    const colour = corner(picture, row);
    for ([_]f64{ row.y, row.y + row.h - list.margin }) |y| {
        if (hasOther(picture, .{ .x = row.x, .y = y, .w = row.w, .h = list.margin }, colour)) return null;
    }
    return colour;
}

fn hasInk(picture: anytype, box: Box) bool {
    return hasOther(picture, box, corner(picture, box));
}

fn hasOther(picture: anytype, box: Box, colour: [3]u8) bool {
    const range = pixels(box);
    for (range.top..range.bottom) |y| for (range.left..range.right) |x| {
        if (!std.meta.eql(picture.at(x, y), colour)) return true;
    };
    return false;
}

/// How far ink can be from its background and still be lost on another one by rounding.
const faint_ink = 8;

/// Whether two boxes of the same size have ink in the same places. What is no more than `faint`
/// from its background may be missing in the other.
fn looksAlike(picture_a: anytype, picture_b: anytype, a: Box, b: Box, faint: u8) bool {
    const one = pixels(a);
    const other = pixels(b);
    const under = [2][3]u8{ corner(picture_a, a), corner(picture_b, b) };
    for (0..@min(one.bottom - one.top, other.bottom - other.top)) |y| for (0..@min(one.right - one.left, other.right - other.left)) |x| {
        const ink = [2]u8{ distance(picture_a.at(one.left + x, one.top + y), under[0]), distance(picture_b.at(other.left + x, other.top + y), under[1]) };
        if ((ink[0] == 0) != (ink[1] == 0) and @max(ink[0], ink[1]) > faint) return false;
    };
    return true;
}

/// The largest difference in one channel.
fn distance(a: [3]u8, b: [3]u8) u8 {
    var most: u8 = 0;
    for (a, b) |x, y| most = @max(most, @max(x, y) - @min(x, y));
    return most;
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
/// Where the cross of a row is, to the right of its label.
const cross = 60;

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
        self.write(24, top + 3, @as(u20, @truncate(std.hash.Wyhash.hash(0, shown.label))));
        self.dots[top + 4][cross] = @splat(1);
    }

    /// Whether the row has the background of a selected one.
    fn paint(self: *Drawing, index: usize, is_selected: bool) void {
        const top = header + index * row_height;
        for (self.dots[top..][0..row_height]) |*line| for (line[0..72]) |*dot| {
            if (dot[0] != 1) dot.* = if (is_selected) .{ 200, 0, 0 } else if (index % 2 == 0) @splat(240) else @splat(250);
        };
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
    return .{ .view = .{ .x = 0, .y = header, .w = 72, .h = 40 }, .labels = all_labels[0..@min(count, 4)], .margin = 3 };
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

test "labels that read the same have to look the same, whatever words they are made of" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    defer model.deinit(testing.allocator);
    for ([_]u8{ 5, 7, 6 }, 1..) |colour, id| {
        try model.rows.append(testing.allocator, .{ .id = @intCast(id), .label = .{ .adjective = 0, .colour = colour, .noun = 0 } });
    }
    const rows = try Shown.of(arena, &model);
    try testing.expectEqualStrings("pretty brown table", rows[0].label);
    var picture: Drawing = .of(rows, 3);
    try testing.expectEqual(null, check(&picture, listOf(3), rows));
    // The other brown, for a row that had this one.
    model.rows.items[0].label.colour = 7;
    const other = try Shown.of(arena, &model);
    try testing.expectEqual(null, compare(&picture, &picture, listOf(3), listOf(3), rows, other));
    // A row that says purple but shows brown.
    picture.row(2, .{ .id = 3, .label = rows[0].label, .is_selected = false });
    try testing.expectEqualDeep(Fault{ .same_text = .{ 1, 3 } }, check(&picture, listOf(3), rows));
}

test "a change next to the labels does not stand in for new labels" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    const was = try testRows(&model, arena, .{ .button = .run });
    const is = try testRows(&model, arena, .{ .button = .update });
    const before: Drawing = .of(was, 1000);
    // The memory of the app is right, and all that changes in the row is its cross.
    var after = before;
    after.dots[header + 5][cross] = @splat(1);
    try testing.expectEqual(null, check(&after, listOf(4), is));
    try testing.expectEqualDeep(Fault{ .label_unchanged = 1 }, compare(&before, &after, listOf(4), listOf(4), was, is));
    // The label is new, but the id next to it moved.
    after = .of(is, 1000);
    try testing.expectEqual(null, compare(&before, &after, listOf(4), listOf(4), was, is));
    after.dots[header + 5][16] = @splat(1);
    try testing.expectEqualDeep(Fault{ .id_changed = 1 }, compare(&before, &after, listOf(4), listOf(4), was, is));
    // Other rows in place of these, first with the old ids and then with the old labels.
    const next = try testRows(&model, arena, .{ .button = .run });
    for ([_]Fault{ .{ .id_unchanged = 1 }, .{ .label_unchanged = 1 } }) |fault| {
        const mixed = try arena.dupe(Shown, next);
        for (mixed, is) |*row, old| if (fault == .id_unchanged) {
            row.id = old.id;
        } else {
            row.label = old.label;
        };
        try testing.expectEqualDeep(fault, compare(&Drawing.of(is, 1000), &Drawing.of(mixed, 1000), listOf(4), listOf(4), is, next));
    }
}

test "a row is selected in all of its width, or not at all" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    _ = try testRows(&model, arena, .{ .button = .run });
    // The operation of the benchmark, from a row that is out of view here.
    const was = try testRows(&model, arena, .{ .select = 5 });
    const is = try testRows(&model, arena, .{ .select = 2 });
    const before: Drawing = .of(was, 1000);
    const good: Drawing = .of(is, 1000);
    try testing.expectEqual(null, check(&good, listOf(4), is));
    try testing.expectEqual(null, compare(&before, &good, listOf(4), listOf(4), was, is));

    const top = header + row_height;
    const red = [3]u8{ 200, 0, 0 };
    // Only the corner, or only some of the pixels without text, are painted.
    for ([_][2]usize{ .{ 0, 0 }, .{ 71, 0 }, .{ 40, 2 }, .{ 0, 9 }, .{ 71, 9 } }) |dot| {
        var fake = before;
        fake.dots[top + dot[1]][dot[0]] = red;
        try testing.expectEqualDeep(Fault{ .patchy = 2 }, check(&fake, listOf(4), is));
    }
    var half = before;
    for (half.dots[top..][0..3]) |*line| @memset(line[0..72], red);
    try testing.expectEqualDeep(Fault{ .patchy = 2 }, check(&half, listOf(4), is));
    // Nothing is painted, or the text goes when the row is.
    try testing.expectEqualDeep(Fault{ .not_selected = 2 }, check(&before, listOf(4), is));
    try testing.expectEqualDeep(Fault{ .unchanged = 2 }, compare(&before, &before, listOf(4), listOf(4), was, is));
    var lost = before;
    lost.paint(1, true);
    try testing.expectEqual(null, compare(&before, &lost, listOf(4), listOf(4), was, is));
    lost.dots[top + 3][4] = red;
    try testing.expectEqualDeep(Fault{ .id_changed = 2 }, compare(&before, &lost, listOf(4), listOf(4), was, is));
}

test "ink that is hardly there may be lost on another background" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{};
    const was = try testRows(&model, arena, .{ .button = .run });
    const is = try testRows(&model, arena, .{ .select = 2 });
    const after: Drawing = .of(is, 1000);
    var before: Drawing = .of(was, 1000);
    const dot = &before.dots[header + row_height + 6][30];
    dot.* = @splat(250 - faint_ink);
    try testing.expectEqual(null, compare(&before, &after, listOf(4), listOf(4), was, is));
    dot.* = @splat(250 - faint_ink - 1);
    try testing.expectEqualDeep(Fault{ .label_changed = 2 }, compare(&before, &after, listOf(4), listOf(4), was, is));
    // On the same background nothing is lost.
    var again = after;
    again.dots[header + 6][30] = @splat(239);
    const updated = try testRows(&model, arena, .{ .button = .update });
    var new: Drawing = .of(updated, 1000);
    new.dots[header + 6][10] = @splat(239);
    try testing.expectEqualDeep(Fault{ .id_changed = 1 }, compare(&after, &new, listOf(4), listOf(4), is, updated));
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
    try testing.expectEqualDeep(Fault.layout, check(&picture, .{ .view = listOf(4).view, .labels = &moved, .margin = 3 }, rows));
    for ([_]f64{ 0, 5, -1, std.math.nan(f64) }) |margin| {
        var other = listOf(4);
        other.margin = margin;
        try testing.expectEqualDeep(Fault.layout, check(&picture, other, rows));
    }
    var beyond = listOf(4);
    beyond.view.h = 41;
    try testing.expectEqualDeep(Fault.layout, check(&picture, beyond, rows));
}
