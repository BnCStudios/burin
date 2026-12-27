# A workspace you can copy

One Zig file is the whole app. The build command picks where it runs. With
Zig 0.17.1, from the Burin checkout:

```sh
zig build new-app -- apps/journal.zig           # write your own copy
zig build run-app -Dapp=apps/journal.zig        # open it in a native window
zig build web-app -Dapp=apps/journal.zig        # write a website to zig-out/web-app
zig build test-app -Dapp=apps/journal.zig       # check it without a window
```

Without `-Dapp` these steps use [workspace.zig](workspace.zig), an editable
field journal with two pages, links, a checklist and a set of entries. Its
`page` and `controls` functions are ordinary Zig functions that belong to the
example. You can rename or delete them.

- `run-app` works on Windows, macOS and Linux with X11 or XWayland. Add
  `-Dapp-assets=DIR` when the app shows images or fonts. Images must be PNG.
  To build for another system, use
  `zig build build-app -Dapp=apps/journal.zig -Dtarget=x86_64-windows`.
- `web-app` pages open straight from `zig-out/web-app/index.html` and work with
  scripts disabled. On a web server they also load Wasm for client navigation.
- `test-app` checks every page at phone, tablet and desktop size. It clicks
  each control and reports layout, contrast and motion defects.

The native window has no server, so it logs form posts and server links. To
handle them, or to choose the window size, call `burin.host.run` from your own
`main` with `Options.on_effect`:

```zig
pub fn main(init: std.process.Init) !void {
    try burin.host.run(@import("journal.zig"), init, .{ .width = 900, .height = 700 });
}
```

On Linux set `link_libc` on that module. For widgets of the operating system
instead of a drawn window, see the [host guide](../navigation.md).

## Compare two versions

`ui.SplitCompare` lays two plates over each other with a divider that follows
the pointer, a finger or the arrow keys. It is one node on every target.

```zig
.{ .split_compare = .{
    .id = 30,
    .label = "North hide",
    .before = .{ .label = "May", .content = &.{.{ .image = .{ .src = "/may.png", .alt = "Low reeds", .width = 640, .height = 360, .fit = .cover } }} },
    .after = .{ .label = "July", .content = &.{.{ .image = .{ .src = "/july.png", .alt = "Tall reeds", .width = 640, .height = 360, .fit = .cover } }} },
} }
```

## Export a portable copy

```sh
zig build preview-bundle verify-wasm "-Dcomponent-app=examples/templates/workspace.zig" -Dsluice=false
```

This checks both routes against the Wasm renderer and writes
`zig-out/preview/preview.zip`. Extract the entire archive to keep links and
styles together. Open `index.html` to read the static pages or serve that
directory over HTTP to use client navigation. The editable source is in
`source/workspace.zig`. Rebuild after editing it. Other templates that import
local files also need those files copied separately.

## See three widths at once

```sh
zig build etch-preview-serve "-Dcomponent-app=examples/templates/workspace.zig" -Dsluice=false
```

Open the printed address. Expand **Field checklist** in one pane, then choose
**Sites** in another. All three panes share the disclosure state and route.
The 390-pixel pane puts controls above the entries. The 768- and 1440-pixel
panes put them alongside. This [development tool](../etch_preview.md) uses
Wasm and a browser adapter. The ordinary site above still works without them.

The web checklist can collapse. Native widgets and canvas currently keep
the checklist expanded. Use a column of text for an always-open checklist
on every target.

## Move the controls

By default the controls sit beside the entries in a track 240 to 320 units
wide. Below 720 units they stack above the entries. To use a different layout,
replace the `ui.arrange(...)` line inside `page` with one of these expressions.

| Placement | Replacement after the heading |
| --- | --- |
| Above | `controls(here), .{ .column = content },` |
| Below | `.{ .column = content }, controls(here),` |
| Omit | `.{ .column = content },` |

To put the controls on the right, swap both the tracks and the children of
the row. They then follow the entries on narrow screens. Reading and keyboard
order follow the tree. For different layouts on the two pages, write either
`ui.Page` inline. A page without any links still has its own URL.

## Change the design

- Edit the colors and spacing at the top of the file. The hover rule applies
  to web links. Keyboard focus keeps its own outline.
- Replace the `.heading` node with your own row, logo, links or other controls,
  or remove it entirely. The app name supplies metadata.
- To add a page, give its `Route` a free block of IDs such as 30, add a
  `page(...)` to `app.pages`, then add a link with `here.id + 3` in `controls`.
  The existing links use offsets 1 and 2. Burin rejects duplicate control IDs.
- To start with a blank page, keep `name`, `pages`, one page's `path` and
  `title`, and an empty `children = &.{}`. All styles and tokens are optional.
