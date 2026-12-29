//! What the driver runs inside the pages, and the HTML of the targets that have none of their own.

const std = @import("std");
const labels = @import("labels.zig");
const targets = @import("targets.zig");
const Allocator = std.mem.Allocator;

/// Runs before any script of a page. It replaces `Math.random` by the generator of `labels.zig`,
/// for the targets that call it, and keeps the exports of WebAssembly instances, for the size of their memory.
pub const preamble = std.fmt.comptimePrint("(() => {{ let state = {d};", .{labels.seed}) ++
    \\
    \\Math.random = () => {
    \\  state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    \\  return ((state >>> 8) % 1000 + 0.25) / 1000;
    \\};
    \\const bench = window.__bench = { exports: [] };
    \\const keep = (instance) => { if (!bench.exports.includes(instance.exports)) bench.exports.push(instance.exports); };
    \\for (const name of ["instantiate", "instantiateStreaming"]) {
    \\  const original = WebAssembly[name];
    \\  WebAssembly[name] = async (...args) => {
    \\    const result = await original.apply(WebAssembly, args);
    \\    keep(result.instance ?? result);
    \\    return result;
    \\  };
    \\}
    \\WebAssembly.Instance = new Proxy(WebAssembly.Instance, {
    \\  construct(target, args) { const instance = new target(...args); keep(instance); return instance; },
    \\});
    \\bench.wasmBytes = () => {
    \\  const buffers = new Set();
    \\  for (const exports of bench.exports) for (const value of Object.values(exports)) if (value instanceof WebAssembly.Memory) buffers.add(value.buffer);
    \\  let total = 0;
    \\  for (const buffer of buffers) total += buffer.byteLength;
    \\  return total;
    \\};
    \\const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));
    \\bench.shows = async (count) => {
    \\  const deadline = performance.now() + 60000;
    \\  await frame();
    \\  while (bench.count() !== count) {
    \\    if (performance.now() > deadline) return bench.count();
    \\    await frame();
    \\  }
    \\  await frame();
    \\  return count;
    \\};
    \\bench.whenReady = async () => {
    \\  while (document.readyState !== "complete" || !bench.isReady()) {
    \\    if (performance.now() > 15000) throw new Error("The page did not get ready");
    \\    await frame();
    \\  }
    \\  return performance.now();
    \\};
    \\
++ "\n";

/// Follows the preamble for targets with a DOM.
const dom_part =
    \\const { rows, id, label, cross, selected, needsWasm } = LAYOUT;
    \\bench.isReady = () => document.querySelector("#run") !== null && (!needsWasm || bench.exports.length > 0);
    \\bench.count = () => document.querySelectorAll(rows).length;
    \\const all = () => Array.from(document.querySelectorAll(rows));
    \\bench.read = () => all().map((row) => ({
    \\  id: Number(row.querySelector(id).textContent),
    \\  label: row.querySelector(label).textContent,
    \\  selected: row.matches(selected) || row.querySelector(selected) !== null,
    \\}));
    \\const byId = () => new Map(all().map((row) => [row.querySelector(id).textContent, row]));
    \\bench.stash = () => { bench.before = byId(); return bench.before.size; };
    \\bench.identity = () => {
    \\  const { before } = bench;
    \\  const owner = new Map(Array.from(before, ([key, row]) => [row, key]));
    \\  const found = { kept: 0, remade: 0, recycled: 0 };
    \\  for (const [key, row] of byId()) {
    \\    if (before.has(key)) { if (before.get(key) === row) found.kept += 1; else found.remade += 1; }
    \\    else if (owner.has(row)) found.recycled += 1;
    \\  }
    \\  bench.before = null;
    \\  return found;
    \\};
    \\bench.point = (part, index) => {
    \\  const element = part === "button" ? document.getElementById(index) : all()[index].querySelector(part === "label" ? label : cross);
    \\  const box = element.getBoundingClientRect();
    \\  return [box.x + box.width / 2, box.y + box.height / 2];
    \\};
    \\})();
;

/// The same questions, answered by the exports of the canvas app.
const canvas_part =
    \\const app = () => bench.exports[0];
    \\bench.isReady = () => bench.exports.length > 0 && app().bench_frames() > 0;
    \\bench.count = () => app().bench_count();
    \\bench.read = () => {
    \\  const decoder = new TextDecoder("utf-8", { fatal: true });
    \\  const selected = app().bench_selected();
    \\  return Array.from({ length: bench.count() }, (_, i) => {
    \\    const id = app().bench_id(i);
    \\    const size = app().bench_label(i);
    \\    return { id, label: decoder.decode(new Uint8Array(app().memory.buffer, app().bench_label_ptr(), size)), selected: id === selected };
    \\  });
    \\};
    \\const box = (kind, number) => {
    \\  const at = app().bench_target(kind, number);
    \\  if (at === 0) return null;
    \\  const [x, y, w, h] = new Float32Array(app().memory.buffer, at, 4);
    \\  return { x, y, w, h };
    \\};
    \\bench.list = () => {
    \\  const labels = [];
    \\  for (let found = box(1, 0); found !== null; found = box(1, labels.length)) labels.push(found);
    \\  return { view: box(3, 0), labels, margin: box(4, 0).h };
    \\};
    \\bench.point = (part, index) => {
    \\  const kind = ["button", "label", "cross"].indexOf(part);
    \\  const number = kind === 0 ? ["run", "runlots", "add", "update", "clear", "swaprows"].indexOf(index) + 1 : index;
    \\  const at = box(kind, number);
    \\  if (at === null) throw new Error("It is not in view");
    \\  return [at.x + at.w / 2, at.y + at.h / 2];
    \\};
    \\})();
;

pub fn script(arena: Allocator, target: *const targets.Target) Allocator.Error![]const u8 {
    const layout = target.layout orelse return preamble ++ canvas_part;
    const json = try std.json.Stringify.valueAlloc(arena, layout, .{});
    return std.mem.concat(arena, u8, &.{ preamble, try std.mem.replaceOwned(u8, arena, dom_part, "LAYOUT", json) });
}

const buttons = [_][2][]const u8{
    .{ "run", "Create 1,000 rows" },        .{ "runlots", "Create 10,000 rows" }, .{ "add", "Append 1,000 rows" },
    .{ "update", "Update every 10th row" }, .{ "clear", "Clear" },                .{ "swaprows", "Swap Rows" },
};

const head = "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<title>{s}</title>\n<link href=\"/css/currentStyle.css\" rel=\"stylesheet\">\n";

/// The page of the Burin DOM app: upstream's header with node ids, and an empty table.
pub fn burinDom(arena: Allocator) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print(head, .{"Burin DOM patches"});
    // Bootstrap's table, for elements that have no class of their own.
    try w.writeAll(
        \\<style>
        \\#rows{margin-bottom:20px}
        \\#rows>div>div>div{display:flex;line-height:1.42857143}
        \\#rows>div>div:nth-of-type(odd){background:#f9f9f9}
        \\#rows>div>div>div:hover{background:#f5f5f5}
        \\#rows>div>div>div:has(>div>button[aria-pressed=true]){background:#f2dede}
        \\#rows p,#rows>div>div>div>div{margin:0;padding:8px;width:8.33333333%;border-top:1px solid #ddd;box-sizing:border-box}
        \\#rows>div>div>div>div:nth-of-type(1){width:33.33333333%}
        \\#rows>div>div>div>div:nth-of-type(3){width:50%}
        \\#rows button{padding:0;border:0;background:none;color:#337ab7;text-align:left}
        \\</style>
        \\<script type="module" src="./burin_dom.mjs"></script>
        \\</head>
        \\<body>
        \\<div id="main"><div class="container">
        \\<div class="jumbotron"><div class="row"><div class="col-md-6"><h1>Burin DOM patches</h1></div><div class="col-md-6"><div class="row">
        \\
    );
    for (buttons, 1..) |button, id| {
        try w.print("<div class=\"col-sm-6 smallpad\"><button type=\"button\" class=\"btn btn-primary btn-block\" id=\"{s}\" data-node-id=\"{d}\">{s}</button></div>\n", .{ button[0], id, button[1] });
    }
    try w.writeAll(
        \\</div></div></div></div>
        \\<div id="rows" data-node-id="7"></div>
        \\</div></div>
        \\</body>
        \\</html>
        \\
    );
    return out.written();
}

/// A page with nothing but `#main`, and a module that fills it.
pub fn empty(arena: Allocator, title: []const u8, module: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, head ++ "</head>\n<body>\n<div id=\"main\"></div>\n<script type=\"module\">\n{s}\n</script>\n</body>\n</html>\n", .{ title, module });
}

const testing = std.testing;

test "each target gets a script of its own" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (&targets.all) |*target| {
        const text = try script(arena, target);
        try testing.expect(std.mem.startsWith(u8, text, "(() => {"));
        try testing.expect(std.mem.endsWith(u8, text, "})();"));
        try testing.expect(std.mem.find(u8, text, "LAYOUT") == null);
        try testing.expectEqual(std.mem.countScalar(u8, text, '{'), std.mem.countScalar(u8, text, '}'));
        try testing.expectEqual(target.layout == null, std.mem.find(u8, text, "bench_frames") != null);
    }
}

test "the Burin page has upstream's buttons with the node ids of the app" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const html = try burinDom(arena_state.allocator());
    for ([_][]const u8{ "id=\"run\" data-node-id=\"1\"", "id=\"swaprows\" data-node-id=\"6\"", "id=\"rows\" data-node-id=\"7\"" }) |part| {
        try testing.expect(std.mem.find(u8, html, part) != null);
    }
}
