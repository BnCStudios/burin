//! What the page has to show after each step, and whether it does.

const std = @import("std");
const labels = @import("labels.zig");
const Allocator = std.mem.Allocator;

pub const Button = enum {
    run,
    runlots,
    add,
    update,
    clear,
    swaprows,
};

/// Rows are counted from 1, as in upstream's selectors.
pub const Action = union(enum) {
    button: Button,
    select: u32,
    remove: u32,
};

pub const Row = struct { id: u32, label: labels.Label };

/// One row as the page reported it.
pub const Seen = struct { id: u32, label: []const u8, selected: bool };

pub const Model = struct {
    variant: labels.Variant = .ascii,
    random: labels.Random = .{},
    next_id: u32 = 1,
    rows: std.ArrayList(Row) = .empty,
    selected: ?u32 = null,

    pub fn deinit(self: *Model, gpa: Allocator) void {
        self.rows.deinit(gpa);
        self.* = undefined;
    }

    fn append(self: *Model, gpa: Allocator, count: u32) Allocator.Error!void {
        try self.rows.ensureUnusedCapacity(gpa, count);
        for (0..count) |_| {
            self.rows.appendAssumeCapacity(.{ .id = self.next_id, .label = .draw(&self.random) });
            self.next_id += 1;
        }
    }

    pub fn apply(self: *Model, gpa: Allocator, action: Action) Allocator.Error!void {
        const rows = &self.rows;
        switch (action) {
            .button => |button| switch (button) {
                .run => {
                    rows.clearRetainingCapacity();
                    try self.append(gpa, 1000);
                },
                .runlots => {
                    rows.clearRetainingCapacity();
                    try self.append(gpa, 10_000);
                },
                .add => try self.append(gpa, 1000),
                .update => {
                    var i: usize = 0;
                    while (i < rows.items.len) : (i += 10) rows.items[i].label.updates += 1;
                },
                .clear => rows.clearRetainingCapacity(),
                .swaprows => if (rows.items.len > 998) std.mem.swap(Row, &rows.items[1], &rows.items[998]),
            },
            .select => |position| self.selected = rows.items[position - 1].id,
            .remove => |position| _ = rows.orderedRemove(position - 1),
        }
    }

    pub const Fault = union(enum) {
        count: struct { want: usize, got: usize },
        id: struct { row: usize, want: u32, got: u32 },
        label: struct { row: usize },
        selected: struct { row: usize, want: bool },

        pub fn format(self: Fault, w: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (self) {
                .count => |f| try w.print("{d} rows instead of {d}", .{ f.got, f.want }),
                .id => |f| try w.print("row {d} has id {d} instead of {d}", .{ f.row, f.got, f.want }),
                .label => |f| try w.print("row {d} has another label", .{f.row}),
                .selected => |f| try w.print("row {d} is {s}selected", .{ f.row, if (f.want) "not " else "" }),
            }
        }
    };

    /// The first difference between the page and this, or null if there is none.
    pub fn check(self: *const Model, seen: []const Seen) ?Fault {
        const rows = self.rows.items;
        if (rows.len != seen.len) return .{ .count = .{ .want = rows.len, .got = seen.len } };
        var buf: [labels.max_len]u8 = undefined;
        for (rows, seen, 1..) |row, got, number| {
            if (row.id != got.id) return .{ .id = .{ .row = number, .want = row.id, .got = got.id } };
            if (!std.mem.eql(u8, row.label.write(self.variant, &buf), got.label)) return .{ .label = .{ .row = number } };
            const want = self.selected == row.id;
            if (want != got.selected) return .{ .selected = .{ .row = number, .want = want } };
        }
        return null;
    }
};

/// What became of the elements of rows during one step, by the ids of those rows.
pub const Identity = struct {
    /// Rows from before that are still there, in the element they had.
    kept: usize,
    /// Rows from before that are still there, in another element.
    remade: usize,
    /// New rows in an element that another row had. A list that is not keyed does that.
    recycled: usize,

    pub fn isKeyed(self: Identity) bool {
        return self.remade == 0 and self.recycled == 0;
    }
};

const testing = std.testing;

const Page = struct {
    arena: std.heap.ArenaAllocator,
    seen: []Seen,

    fn of(model: *const Model) !Page {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        const seen = try arena.allocator().alloc(Seen, model.rows.items.len);
        var buf: [labels.max_len]u8 = undefined;
        for (seen, model.rows.items) |*out, row| out.* = .{
            .id = row.id,
            .label = try arena.allocator().dupe(u8, row.label.write(model.variant, &buf)),
            .selected = model.selected == row.id,
        };
        return .{ .arena = arena, .seen = seen };
    }

    fn deinit(self: *Page) void {
        self.arena.deinit();
    }
};

fn expectFault(want: std.meta.Tag(Model.Fault), row: usize, fault: ?Model.Fault) !void {
    try testing.expect(fault != null);
    try testing.expectEqual(want, std.meta.activeTag(fault.?));
    switch (fault.?) {
        .count => {},
        inline else => |f| try testing.expectEqual(row, f.row),
    }
}

test "a page that swapped the wrong rows, or none, is refused" {
    var model: Model = .{};
    defer model.deinit(testing.allocator);
    try model.apply(testing.allocator, .{ .button = .run });
    var before: Page = try .of(&model);
    defer before.deinit();
    try model.apply(testing.allocator, .{ .button = .swaprows });
    try testing.expectEqual(999, model.rows.items[1].id);
    try testing.expectEqual(2, model.rows.items[998].id);
    try expectFault(.id, 2, model.check(before.seen));
    // One row further than it should be.
    std.mem.swap(Seen, &before.seen[1], &before.seen[999]);
    try expectFault(.id, 2, model.check(before.seen));
    std.mem.swap(Seen, &before.seen[1], &before.seen[999]);
    std.mem.swap(Seen, &before.seen[1], &before.seen[998]);
    try testing.expect(model.check(before.seen) == null);
}

test "an update changes rows 1, 11, 21 and so on, and no others" {
    var model: Model = .{ .variant = .utf8 };
    defer model.deinit(testing.allocator);
    try model.apply(testing.allocator, .{ .button = .run });
    var before: Page = try .of(&model);
    defer before.deinit();
    try model.apply(testing.allocator, .{ .button = .update });
    var after: Page = try .of(&model);
    defer after.deinit();
    var changed: usize = 0;
    for (before.seen, after.seen, 0..) |a, b, i| {
        const differs = !std.mem.eql(u8, a.label, b.label);
        try testing.expectEqual(i % 10 == 0, differs);
        try testing.expectEqual(differs, std.mem.endsWith(u8, b.label, labels.suffix));
        changed += @intFromBool(differs);
    }
    try testing.expectEqual(100, changed);
    try testing.expect(model.check(after.seen) == null);
    try expectFault(.label, 1, model.check(before.seen));
    // A page that forgot the last of them.
    after.seen[990].label = before.seen[990].label;
    try expectFault(.label, 991, model.check(after.seen));
    // And one that updated a row too many.
    after.seen[990].label = "x !!!";
    try expectFault(.label, 991, model.check(after.seen));
}

test "ids go on after rows were replaced, cleared and appended" {
    var model: Model = .{};
    defer model.deinit(testing.allocator);
    for ([_]Button{ .run, .run, .clear, .run, .add }) |button| try model.apply(testing.allocator, .{ .button = button });
    try testing.expectEqual(2000, model.rows.items.len);
    try testing.expectEqual(2001, model.rows.items[0].id);
    try testing.expectEqual(4000, model.rows.items[1999].id);
    try model.apply(testing.allocator, .{ .button = .runlots });
    try testing.expectEqual(10_000, model.rows.items.len);
}

test "count, selection and removal are all checked" {
    var model: Model = .{};
    defer model.deinit(testing.allocator);
    try model.apply(testing.allocator, .{ .button = .run });
    try model.apply(testing.allocator, .{ .select = 5 });
    try model.apply(testing.allocator, .{ .select = 2 });
    var page: Page = try .of(&model);
    defer page.deinit();
    try testing.expect(model.check(page.seen) == null);
    try expectFault(.count, 0, model.check(page.seen[1..]));
    page.seen[4].selected = true;
    try expectFault(.selected, 5, model.check(page.seen));
    page.seen[4].selected = false;
    page.seen[1].selected = false;
    try expectFault(.selected, 2, model.check(page.seen));
    try model.apply(testing.allocator, .{ .remove = 4 });
    try testing.expectEqual(5, model.rows.items[3].id);
    try testing.expectEqual(999, model.rows.items.len);
}

test "only a list that keeps elements with their rows is keyed" {
    try testing.expect((Identity{ .kept = 1000, .remade = 0, .recycled = 0 }).isKeyed());
    try testing.expect(!(Identity{ .kept = 998, .remade = 2, .recycled = 0 }).isKeyed());
    try testing.expect(!(Identity{ .kept = 0, .remade = 0, .recycled = 1000 }).isKeyed());
}
