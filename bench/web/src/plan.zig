//! The operations, what comes before each of them, and in which order the targets take turns.
//!
//! Warmup, CPU slowdown and row numbers are those of js-framework-benchmark at the commit that
//! `build.zig.zon` pins (`webdriver-ts/src/benchmarksCommon.ts` and `benchmarksPuppeteer.ts`).

const std = @import("std");
const model = @import("model.zig");
const Action = model.Action;

pub const Op = enum {
    create_1k,
    replace_1k,
    partial_update,
    select_row,
    swap_rows,
    remove_row,
    create_10k,
    append_1k,
    clear_1k,

    pub fn title(self: Op) []const u8 {
        return switch (self) {
            .create_1k => "create 1,000 rows",
            .replace_1k => "replace 1,000 rows",
            .partial_update => "update every 10th of 1,000",
            .select_row => "select a row",
            .swap_rows => "swap rows 2 and 999",
            .remove_row => "remove a row",
            .create_10k => "create 10,000 rows",
            .append_1k => "append 1,000 to 1,000",
            .clear_1k => "clear 1,000 rows",
        };
    }

    /// How many times slower the processor is made for the timed action.
    pub fn slowdown(self: Op) u8 {
        return switch (self) {
            .partial_update, .select_row, .swap_rows, .clear_1k => 4,
            .remove_row => 2,
            .create_1k, .replace_1k, .create_10k, .append_1k => 1,
        };
    }

    /// The actions before the timed one, which are the warmup and what the action needs.
    pub fn setup(self: Op) []const Action {
        const run: Action = .{ .button = .run };
        const clear: Action = .{ .button = .clear };
        const update: Action = .{ .button = .update };
        const swap: Action = .{ .button = .swaprows };
        const cycles = [_]Action{ run, clear, run, clear, run, clear, run, clear, run, clear };
        return switch (self) {
            .create_1k, .create_10k => &cycles,
            .replace_1k => &@as([5]Action, @splat(run)),
            .partial_update => &.{ run, update, update, update },
            .select_row => &.{ run, .{ .select = 5 } },
            .swap_rows => &([_]Action{run} ++ @as([6]Action, @splat(swap))),
            .remove_row => &.{ run, .{ .remove = 9 }, .{ .remove = 8 }, .{ .remove = 7 }, .{ .remove = 6 }, .{ .remove = 5 }, .{ .remove = 6 } },
            .append_1k, .clear_1k => &(cycles ++ .{run}),
        };
    }

    pub fn timed(self: Op) Action {
        return switch (self) {
            .create_1k, .replace_1k => .{ .button = .run },
            .partial_update => .{ .button = .update },
            .select_row => .{ .select = 2 },
            .swap_rows => .{ .button = .swaprows },
            .remove_row => .{ .remove = 4 },
            .create_10k => .{ .button = .runlots },
            .append_1k => .{ .button = .add },
            .clear_1k => .{ .button = .clear },
        };
    }
};

/// Repeated with labels that are not ASCII.
pub const utf8_ops = [_]Op{ .create_1k, .partial_update };

/// Who goes when. Each round starts one further along, and every other round runs backwards, so
/// that nobody always follows the same neighbour or always comes last on a warm machine. Within
/// `2 * out.len` rounds everybody has every place twice.
pub fn turns(out: []usize, round: usize) void {
    const count = out.len;
    for (out, 0..) |*target, place| {
        const along = if (round % 2 == 0) place else count - 1 - place;
        target.* = (along + round / 2) % count;
    }
}

/// The first of the names in `list`, with commas between them, that is not in `known`.
pub fn unknownName(list: []const u8, known: []const []const u8) ?[]const u8 {
    var names = std.mem.splitScalar(u8, list, ',');
    next: while (names.next()) |name| {
        for (known) |one| if (std.mem.eql(u8, one, name)) continue :next;
        return name;
    }
    return null;
}

const testing = std.testing;

test "a misspelt name is found, and so is an empty one" {
    const known = std.meta.fieldNames(Op);
    try testing.expect(unknownName("create_1k,clear_1k", known) == null);
    try testing.expectEqualStrings("create_1kk", unknownName("clear_1k,create_1kk", known).?);
    try testing.expectEqualStrings("", unknownName("create_1k,", known).?);
    try testing.expectEqualStrings("", unknownName("", known).?);
}

test "every target gets every place equally often" {
    inline for (1..9) |count| {
        var places: [count][count]usize = @splat(@splat(0));
        var follows: [count][count]usize = @splat(@splat(0));
        for (0..2 * count) |round| {
            var order: [count]usize = undefined;
            turns(&order, round);
            var seen: [count]bool = @splat(false);
            for (order, 0..) |target, place| {
                try testing.expect(!seen[target]);
                seen[target] = true;
                places[target][place] += 1;
                if (place > 0) follows[target][order[place - 1]] += 1;
            }
        }
        for (places) |row| for (row) |times| try testing.expectEqual(2, times);
        if (count > 3) for (follows, 0..) |row, target| {
            // Nobody comes right after the same one in more than half of the rounds.
            for (row, 0..) |times, other| if (other != target) try testing.expect(times <= count);
        };
    }
}

test "the timed action starts from the rows it is about" {
    for (std.enums.values(Op)) |op| {
        var m: model.Model = .{};
        defer m.deinit(testing.allocator);
        for (op.setup()) |action| try m.apply(testing.allocator, action);
        const want: usize = switch (op) {
            .create_1k, .create_10k => 0,
            .remove_row => 994,
            else => 1000,
        };
        try testing.expectEqual(want, m.rows.items.len);
        const before = m.next_id;
        try m.apply(testing.allocator, op.timed());
        const made: u32 = switch (op) {
            .create_1k, .replace_1k, .append_1k => 1000,
            .create_10k => 10_000,
            else => 0,
        };
        try testing.expectEqual(made, m.next_id - before);
        try testing.expectEqual(op == .select_row, m.selected != null);
        // Six swaps before the seventh leave the rows as they were made.
        if (op == .swap_rows) try testing.expectEqual(999, m.rows.items[1].id);
    }
}
