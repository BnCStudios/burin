# Web framework benchmark

The keyed [js-framework-benchmark](https://github.com/krausest/js-framework-benchmark) for Burin and five others, with a driver in Zig. From the root of the repository:

```sh
zig build bench-web
```

The results are `bench/web/zig-out/results/scorecard.md` and `scorecard.json`. The first run downloads and builds everything, about 4 GB. A full run then takes most of an hour, and wants a machine that does nothing else.

Try a change on a few samples first:

```sh
zig build bench-web -- --smoke --targets vanillajs,burin-dom --ops create_1k,swap_rows
```

`-- --help` lists the other options.

## What it needs

- Linux on x86_64, with user namespaces, because the sandbox of the browser stays on
- `node` and `npm`, for SolidJS and Svelte
- `rustup`, for Dioxus; the toolchain goes to `zig-out/work` and leaves yours alone
- The shared libraries of a desktop Chrome, such as `libcups2` and `libnss3`

Everything stays in `bench/web`, apart from Zig's own cache and that of the Blood compiler, which refuses to have it in a checkout. That one is `burin-bench-web` in `$XDG_CACHE_HOME` or `~/.cache`, which therefore has to be outside the repository.

Zig fetches the rest, at the versions and hashes in `build.zig.zon`: Chrome for Testing, js-framework-benchmark, blood-web, Blood, wasm-bindgen, Binaryen and the WASI SDK. Any other browser version is refused.

## What it does

`src/stage.zig` builds the pages. Vanilla JS, SolidJS, Svelte and Dioxus are upstream's own implementations, built for production from their lock files. blood-web and the two Burin apps are in `apps`.

`src/driver.zig` runs them in the browser through [loupe](https://github.com/William-BnCRocks/loupe).

1. Each operation runs once without a clock. The driver compares the id, label and selection of every row with a model, and checks that rows kept their elements. For the canvas it also looks at the rows in view in screenshots: their ids, labels and backgrounds have to change where they should and nowhere else. A target that fails gets no time for that operation.
2. The operations are timed from the input to the end of the commit, with upstream's warmup, CPU slowdown and rules for reading the trace. The targets take turns, in an order that changes each round. A sample is taken again if script or layout still ran after its last commit. Upstream takes off what a page waits for an animation frame beyond 16 ms; here only time in which the main thread did nothing at all counts as waiting.
3. File sizes and memory follow, one target after the other. For the start the targets take turns again.

Each median comes with a 95% interval. A cell whose interval is wider than 10% to either side is marked as too noisy instead of getting a ratio, in the JSON too, and so is one that never settled. Either also withholds the mean of its target. The scorecard also records the load of the machine during the run.

Only targets that do the same work are compared by ratios and a mean, and each kind of work has a table of its own:

- **Keyed HTML table**: Vanilla JS, SolidJS, Svelte, Dioxus and blood-web.
- **Other elements**: Burin DOM patches. Its rows are not a table, and the app writes each patch by hand instead of comparing lists.
- **Canvas**: Burin canvas. It has no elements and draws only the rows in view.

The memory gate: creating and clearing 10,000 rows may leave at most 1 MiB in the page heap over the idle page. That limit was fixed before the first measurement. The first version of the gate, in 97cf827a, had the same limit for WebAssembly memory as well. That half was dropped later, in dd398318, because that memory cannot shrink and so shows the most that a page ever needed instead of what it keeps. The scorecard has its peak growth and does not judge it. The change is to the advantage of targets that keep their rows in WebAssembly memory.

All targets show the same labels. Vanilla JS, SolidJS, Svelte and Dioxus call `Math.random`, which the driver replaces by a seeded generator. blood-web and the Burin apps never call it and have that generator in their WebAssembly.

The scorecard lists the known differences from upstream, and what is particular about a target. It leaves out the name of the machine unless `--host-name` asks for it.

What needs no browser is in `src/core.zig`. `zig build test` in the root runs its tests.

## Licences

Nothing of the others is copied into this repository. js-framework-benchmark is Apache-2.0, by Stefan Krause and contributors, and says ISC for its Dioxus implementation. blood-web is MIT. `src/labels.zig` has upstream's word lists.
