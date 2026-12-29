//! What is compared.

const std = @import("std");

/// Commit of js-framework-benchmark. `build.zig.zon` has the same one.
pub const upstream_commit = "b1b9f732a174c03f5bc9ecc8b1aeec89ff04b144";
pub const blood_web_commit = "49f7dca595840836a4edbdd2894113de9f5e3cd0";

/// CSS selectors. All but `rows` start at a row.
pub const Layout = struct {
    rows: []const u8,
    id: []const u8,
    label: []const u8,
    cross: []const u8,
    /// Matches a selected row, or something in it.
    selected: []const u8,
    needsWasm: bool = false,
};

/// What a target does for an operation. Only targets that do the same are compared by numbers.
pub const Workload = enum {
    /// Upstream's: a table with an element for every row, kept by its key.
    keyed_table,
    /// Every row has elements, but others than upstream's table, and not by a keyed update.
    other_dom,
    /// No elements, and only the rows in view.
    canvas,

    pub fn title(self: Workload) []const u8 {
        return switch (self) {
            .keyed_table => "Keyed HTML table",
            .other_dom => "Other elements",
            .canvas => "Canvas, only the rows in view",
        };
    }

    pub fn description(self: Workload) []const u8 {
        return switch (self) {
            .keyed_table => "The work of upstream's keyed benchmark, so these are compared with each other.",
            .other_dom => "Every row is in the page, but in other elements than upstream's table, and the app says itself what changes instead of comparing lists. The targets above do other work, so there is no ratio and no mean.",
            .canvas => "Not the work of the targets above: there are no elements, and only the rows in view are drawn. There is no ratio and no mean.",
        };
    }
};

pub const Target = struct {
    id: []const u8,
    name: []const u8,
    source: []const u8,
    license: []const u8,
    workload: Workload = .keyed_table,
    /// Null for a canvas, which has no rows in the DOM.
    layout: ?Layout,
    notes: []const []const u8 = &.{},
    /// Why there are no rows with labels that are not ASCII.
    no_utf8: ?[]const u8 = null,
};

const upstream_layout: Layout = .{
    .rows = "tbody>tr",
    .id = "td:nth-of-type(1)",
    .label = "td:nth-of-type(2)>a",
    .cross = "td:nth-of-type(3)>a>span:nth-of-type(1)",
    .selected = "tr.danger",
};

fn withWasm(layout: Layout) Layout {
    var changed = layout;
    changed.needsWasm = true;
    return changed;
}

fn upstream(comptime name: []const u8) []const u8 {
    return "js-framework-benchmark `frameworks/keyed/" ++ name ++ "` at " ++ upstream_commit;
}

pub const all = [_]Target{
    .{
        .id = "vanillajs",
        .name = "Vanilla JS",
        .source = upstream("vanillajs"),
        .license = "Apache-2.0, by Stefan Krause and contributors",
        .layout = upstream_layout,
        .notes = &.{"The baseline. Not minified, as upstream ships it."},
    },
    .{
        .id = "solid",
        .name = "SolidJS",
        .source = upstream("solid"),
        .license = "Apache-2.0, by the js-framework-benchmark contributors",
        .layout = upstream_layout,
    },
    .{
        .id = "svelte",
        .name = "Svelte 5",
        .source = upstream("svelte"),
        .license = "Apache-2.0, by the js-framework-benchmark contributors",
        .layout = upstream_layout,
    },
    .{
        .id = "dioxus",
        .name = "Dioxus",
        .source = upstream("dioxus"),
        .license = "ISC, by the js-framework-benchmark contributors",
        .layout = withWasm(upstream_layout),
        .notes = &.{"Upstream commits a bundle; this one is built from its source with `dioxus.lock`, `wasm-bindgen` and `wasm-opt -O4`, which are the steps of its `trunk build --release`."},
    },
    .{
        .id = "bloodweb",
        .name = "blood-web",
        .source = "bench/web/apps/bloodbench, for anomalyco/blood-web at " ++ blood_web_commit,
        .license = "blood-web is MIT",
        .layout = withWasm(upstream_layout),
        .notes = &.{"Upstream has no implementation, so this one was written here with the `SlotList` that the documentation of blood-web recommends for long flat lists. Its authors have not reviewed it."},
    },
    .{
        .id = "burin-dom",
        .name = "Burin DOM patches",
        .source = "bench/web/apps/burin_dom.zig",
        .license = "Part of this repository",
        .workload = .other_dom,
        .layout = .{
            .rows = "#rows>div>div>div",
            .id = "p",
            .label = "div:nth-of-type(1)>button",
            .cross = "div:nth-of-type(2)>button>span",
            .selected = "button[aria-pressed=true]",
            .needsWasm = true,
        },
        .notes = &.{
            "**Its patches are written by hand.** The app says for each operation which nodes change, and nothing compares an old list with a new one. The other targets with elements find that out with the update machinery of their framework, except Vanilla JS, which is written by hand too.",
            "The rows are `div`, `p`, `button` and `span` elements in a flexbox instead of a table, because Burin's patches have no table elements.",
            "The selected row is marked by `aria-pressed` on its button instead of a class, because patches cannot set a class.",
            "Each row sits in a slot element, because patches cannot move a node among its siblings. A swap makes two rows change slots.",
            "Burin ships its DOM host as readable source, which is not minified here.",
            "The elements for a row come to 9.001, because clearing removes the element around the rows as well and creating 1,000 rows makes it again.",
        },
    },
    .{
        .id = "burin-canvas",
        .name = "Burin canvas",
        .source = "bench/web/apps/burin_canvas.zig",
        .license = "Part of this repository",
        .workload = .canvas,
        .layout = null,
        .notes = &.{
            "**Not the same work.** It draws only the rows in view, on a WebGL2 canvas. Rows have no elements, no accessibility tree, no text selection and no search in the page.",
            "It draws in every animation frame, so its time ends with the commit of the first frame after the input. The GPU process draws after that, which is not in the time.",
            "This browser draws WebGL in software. The script of a frame takes a few milliseconds, but the page waits for the frames that are still being drawn, and that wait is most of the time in this column. With a GPU it would be another number.",
            "Its checks read the rows from the app's own memory. Screenshots before and after each operation then have to show, in the list and apart from the header and the scrollbar, text for each row in view, a difference between rows wherever their labels differ, the selection over the whole width of its row, and new ids, labels and backgrounds in exactly the rows that have new ones. They do not read the text.",
        },
        .no_utf8 = "the font that Burin's glyph atlas has built in covers ASCII only, and the app ships no other",
    },
};

pub fn find(id: []const u8) ?*const Target {
    return for (&all) |*target| {
        if (std.mem.eql(u8, target.id, id)) break target;
    } else null;
}

test "ids are different, and the baseline is there" {
    for (all, 0..) |target, i| for (all[0..i]) |other| try std.testing.expect(!std.mem.eql(u8, target.id, other.id));
    try std.testing.expect(find(@import("scorecard.zig").baseline) != null);
    try std.testing.expect(find("react") == null);
}

test "only the targets with upstream's table count as the same work" {
    for (&all) |*target| {
        const has_table = if (target.layout) |layout| std.mem.eql(u8, layout.rows, upstream_layout.rows) else false;
        try std.testing.expectEqual(has_table, target.workload == .keyed_table);
        try std.testing.expectEqual(target.layout == null, target.workload == .canvas);
    }
}
