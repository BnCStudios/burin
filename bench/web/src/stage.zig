//! Builds the pages of all targets into one directory, `<id>-<ascii|utf8>/index.html` each.
//!
//! The targets of js-framework-benchmark are built from its sources as they are, in production
//! mode and with their lockfiles. Caches and toolchains that this needs go to the work directory,
//! never into those of the user.

const std = @import("std");
const burin = @import("burin");
const core = @import("core");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const Variant = core.labels.Variant;

const rust_version = "1.98.1";
const wasm_target = "wasm32-unknown-unknown";
const variants = std.enums.values(Variant);

/// Paths that `build.zig` gives as `--name path`.
const Paths = struct {
    krausest: []const u8 = "",
    bindgen: []const u8 = "",
    binaryen: []const u8 = "",
    blood: []const u8 = "",
    @"blood-web": []const u8 = "",
    wasi: []const u8 = "",
    apps: []const u8 = "",
    lock: []const u8 = "",
    hosts: []const u8 = "",
    @"dom-ascii": []const u8 = "",
    @"dom-utf8": []const u8 = "",
    @"canvas-ascii": []const u8 = "",
    work: []const u8 = "",
    out: []const u8 = "",
};

const Stage = struct {
    arena: Allocator,
    io: Io,
    environ: *const std.process.Environ.Map,
    paths: *const Paths,
    name: []const u8,
    version: []const u8 = "",
    failure: ?anyerror = null,

    fn join(self: *Stage, parts: []const []const u8) ![]const u8 {
        return std.fs.path.join(self.arena, parts);
    }

    fn site(self: *Stage, variant: Variant) ![]const u8 {
        const path = try self.join(&.{ self.paths.out, try std.fmt.allocPrint(self.arena, "{s}-{t}", .{ self.name, variant }) });
        try Dir.cwd().createDirPath(self.io, path);
        return path;
    }

    fn read(self: *Stage, path: []const u8) ![]const u8 {
        return Dir.cwd().readFileAlloc(self.io, path, self.arena, .limited(64 << 20));
    }

    fn write(self: *Stage, path: []const u8, text: []const u8) !void {
        if (std.fs.path.dirname(path)) |parent| try Dir.cwd().createDirPath(self.io, parent);
        try Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = text });
    }

    /// Copies a file or a whole directory.
    fn copy(self: *Stage, from: []const u8, to: []const u8) !void {
        const info = try Dir.cwd().statFile(self.io, from, .{});
        if (info.kind != .directory) {
            if (std.fs.path.dirname(to)) |parent| try Dir.cwd().createDirPath(self.io, parent);
            return Dir.cwd().copyFile(from, Dir.cwd(), to, self.io, .{});
        }
        try Dir.cwd().createDirPath(self.io, to);
        var dir = try Dir.cwd().openDir(self.io, from, .{ .iterate = true });
        defer dir.close(self.io);
        var entries = dir.iterate();
        while (try entries.next(self.io)) |entry| {
            if (entry.kind == .file or entry.kind == .directory) try self.copy(try self.join(&.{ from, entry.name }), try self.join(&.{ to, entry.name }));
        }
    }

    /// A fresh directory for this target below the work directory.
    fn fresh(self: *Stage) ![]const u8 {
        const path = try self.join(&.{ self.paths.work, "build", self.name });
        try Dir.cwd().deleteTree(self.io, path);
        try Dir.cwd().createDirPath(self.io, path);
        return path;
    }

    fn run(self: *Stage, cwd: []const u8, argv: []const []const u8, environ: *const std.process.Environ.Map) !void {
        const started: Io.Timestamp = .now(self.io, .awake);
        const done = std.process.run(self.arena, self.io, .{ .argv = argv, .cwd = .{ .path = cwd }, .environ_map = environ }) catch |err| {
            std.debug.print("{s}: cannot run {s}: {t}\n", .{ self.name, argv[0], err });
            return err;
        };
        const seconds = @divTrunc(started.durationTo(.now(self.io, .awake)).nanoseconds, std.time.ns_per_s);
        if (done.term == .exited and done.term.exited == 0) {
            std.debug.print("{s}: {s} took {d} s\n", .{ self.name, std.fs.path.basename(argv[0]), seconds });
            return;
        }
        std.debug.print("{s}: failed in {s}:", .{ self.name, cwd });
        for (argv) |arg| std.debug.print(" {s}", .{arg});
        std.debug.print("\n{s}{s}\n", .{ done.stdout, done.stderr });
        return error.CommandFailed;
    }

    /// The source of a target with the words of the variant.
    fn source(self: *Stage, path: []const u8, variant: Variant) ![]const u8 {
        const text = try self.read(path);
        return switch (variant) {
            .ascii => text,
            .utf8 => core.words.replaceAll(self.arena, text) catch |err| {
                std.debug.print("{s}: the words in {s} are not those of upstream\n", .{ self.name, path });
                return err;
            },
        };
    }

    fn upstream(self: *Stage) ![]const u8 {
        return self.join(&.{ self.paths.krausest, "frameworks", "keyed", self.name });
    }

    fn vanillajs(self: *Stage) !void {
        const from = try self.upstream();
        for (variants) |variant| {
            const to = try self.site(variant);
            try self.copy(try self.join(&.{ from, "index.html" }), try self.join(&.{ to, "index.html" }));
            try self.write(try self.join(&.{ to, "src", "Main.js" }), try self.source(try self.join(&.{ from, "src", "Main.js" }), variant));
        }
        self.version = "without a version";
    }

    fn solid(self: *Stage) !void {
        try self.rollup("main.jsx", "solid-js");
    }

    fn svelte(self: *Stage) !void {
        try self.rollup("Main.svelte", "svelte");
    }

    fn rollup(self: *Stage, main_file: []const u8, package: []const u8) !void {
        const from = try self.upstream();
        const build = try self.fresh();
        try self.copy(from, build);
        var environ = try self.environ.clone(self.arena);
        try environ.put("npm_config_cache", try self.join(&.{ self.paths.work, "npm" }));
        for ([_][]const u8{ "npm_config_audit", "npm_config_fund", "npm_config_update_notifier" }) |name| try environ.put(name, "false");
        try self.run(build, &.{ "npm", "ci", "--ignore-scripts" }, &environ);
        const main_path = [_][]const u8{ "src", main_file };
        for (variants) |variant| {
            try self.write(try self.join(&.{ build, main_path[0], main_path[1] }), try self.source(try self.join(&.{ from, main_path[0], main_path[1] }), variant));
            try self.run(build, &.{ "npx", "--no-install", "rollup", "-c", "--environment", "production" }, &environ);
            const to = try self.site(variant);
            try self.copy(try self.join(&.{ build, "index.html" }), try self.join(&.{ to, "index.html" }));
            try self.copy(try self.join(&.{ build, "dist", "main.js" }), try self.join(&.{ to, "dist", "main.js" }));
        }
        const manifest = try std.json.parseFromSliceLeaky(struct { version: []const u8 }, self.arena, try self.read(try self.join(&.{ build, "node_modules", package, "package.json" })), .{ .ignore_unknown_fields = true });
        self.version = manifest.version;
    }

    fn dioxus(self: *Stage) !void {
        const from = try self.upstream();
        const build = try self.fresh();
        for ([_][]const u8{ "Cargo.toml", "src" }) |name| try self.copy(try self.join(&.{ from, name }), try self.join(&.{ build, name }));
        const lock = try self.read(self.paths.lock);
        try self.write(try self.join(&.{ build, "Cargo.lock" }), lock);
        var environ = try self.environ.clone(self.arena);
        try environ.put("RUSTUP_HOME", try self.join(&.{ self.paths.work, "rustup" }));
        try environ.put("CARGO_HOME", try self.join(&.{ self.paths.work, "cargo" }));
        const target_dir = try self.join(&.{ self.paths.work, "target" });
        try environ.put("CARGO_TARGET_DIR", target_dir);
        try self.run(build, &.{ "rustup", "toolchain", "install", rust_version, "--profile", "minimal", "--target", wasm_target, "--no-self-update" }, &environ);
        for (variants) |variant| {
            try self.write(try self.join(&.{ build, "src", "main.rs" }), try self.source(try self.join(&.{ from, "src", "main.rs" }), variant));
            try self.run(build, &.{ "rustup", "run", rust_version, "cargo", "build", "--locked", "--release", "--target", wasm_target }, &environ);
            const to = try self.site(variant);
            try self.run(build, &.{
                try self.join(&.{ self.paths.bindgen, "wasm-bindgen" }),                          "--target",  "web",
                "--no-typescript",                                                                "--out-dir", to,
                try self.join(&.{ target_dir, wasm_target, "release", "dioxus_benchmark.wasm" }),
            }, &environ);
            const wasm = try self.join(&.{ to, "dioxus_benchmark_bg.wasm" });
            // The features that rustc turns on for this target. The binary no longer says so.
            try self.run(build, &.{
                try self.join(&.{ self.paths.binaryen, "bin", "wasm-opt" }), "-O4",                               "--enable-bulk-memory",     "--enable-multivalue",
                "--enable-mutable-globals",                                  "--enable-nontrapping-float-to-int", "--enable-reference-types", "--enable-sign-ext",
                wasm,                                                        "-o",                                wasm,
            }, &environ);
            try self.write(try self.join(&.{ to, "index.html" }), try core.page.empty(self.arena, "Dioxus", "import init from './dioxus_benchmark.js';\nawait init();"));
        }
        self.version = lockedVersion(lock, "dioxus") orelse return error.NotInLockfile;
    }

    fn bloodweb(self: *Stage) !void {
        const build = try self.fresh();
        try self.copy(self.paths.@"blood-web", build);
        const workspace = try self.join(&.{ build, "workspace.blood" });
        const member = "\"examples/crud\",";
        const listed = try self.read(workspace);
        if (std.mem.count(u8, listed, member) != 2) return error.UnexpectedWorkspace;
        try self.write(workspace, try std.mem.replaceOwned(u8, self.arena, listed, member, member ++ " \"examples/bloodbench\","));
        const from = try self.join(&.{ self.paths.apps, "bloodbench" });
        const package = try self.join(&.{ build, "examples", "bloodbench" });
        try self.copy(from, package);

        var environ = try self.environ.clone(self.arena);
        const bin = try self.join(&.{ self.paths.wasi, "bin" });
        try environ.put("PATH", try std.mem.concat(self.arena, u8, &.{ bin, ":", environ.get("PATH") orelse "" }));
        try environ.put("BLOOD_CC", try self.join(&.{ bin, "clang" }));
        // The compiler refuses one that others could write to, and one inside a checkout.
        const caches = environ.get("XDG_CACHE_HOME") orelse try self.join(&.{ environ.get("HOME") orelse return error.NoHome, ".cache" });
        const cache = try self.join(&.{ caches, "burin-bench-web", "blood" });
        _ = try Dir.cwd().createDirPathStatus(self.io, cache, .fromMode(0o700));
        try environ.put("BLOOD_CACHE_DIR", cache);
        for (variants) |variant| {
            try self.write(try self.join(&.{ package, "bloodbench.blood" }), try self.source(try self.join(&.{ from, "bloodbench.blood" }), variant));
            const to = try self.site(variant);
            try self.run(build, &.{
                try self.join(&.{ self.paths.blood, "blood" }), "--db",            try self.join(&.{ self.paths.work, "blood-db" }),
                "build",                                        "bloodbench.root", "-o",
                try self.join(&.{ to, "app.wasm" }),            "--emit",          "cdylib",
                "--target",                                     wasm_target,       "--opt",
                "3",
            }, &environ);
            try self.copy(try self.join(&.{ build, "js", "blood-dom.min.js" }), try self.join(&.{ to, "blood-dom.min.js" }));
            try self.write(try self.join(&.{ to, "index.html" }), try core.page.empty(self.arena, "blood-web", "import { mountWasm } from './blood-dom.min.js';\nawait mountWasm('./app.wasm', document.getElementById('main'));"));
        }
        self.version = core.targets.blood_web_commit[0..12] ++ " with Blood 0.0.23";
    }

    fn burinDom(self: *Stage) !void {
        for (variants, [_][]const u8{ self.paths.@"dom-ascii", self.paths.@"dom-utf8" }) |variant, wasm| {
            const to = try self.site(variant);
            try self.copy(wasm, try self.join(&.{ to, "app.wasm" }));
            try self.copy(try self.join(&.{ self.paths.apps, "burin_dom.mjs" }), try self.join(&.{ to, "burin_dom.mjs" }));
            try self.copy(try self.join(&.{ self.paths.hosts, "burin_dom.mjs" }), try self.join(&.{ to, "burin_host.mjs" }));
            try self.write(try self.join(&.{ to, "index.html" }), try core.page.burinDom(self.arena));
        }
        self.version = "of this commit";
    }

    fn burinCanvas(self: *Stage) !void {
        const to = try self.site(.ascii);
        try self.copy(self.paths.@"canvas-ascii", try self.join(&.{ to, "app.wasm" }));
        for ([_][]const u8{ "burin_app.mjs", "burin_effects.mjs", "burin_dom_effects.mjs", "burin_dom.mjs" }) |name| {
            try self.copy(try self.join(&.{ self.paths.hosts, name }), try self.join(&.{ to, name }));
        }
        const shell: burin.web_app.ShellSpec = .{
            .title = "Burin canvas",
            .app_wasm_url = "./app.wasm",
            .dom_host_url = "./burin_dom.mjs",
            .app_host_url = "./burin_app.mjs",
            .stylesheet_url = "./burin_app.css",
            .initial_theme_mode = .light,
        };
        const buf = try self.arena.alloc(u8, 64 * 1024);
        try self.write(try self.join(&.{ to, "index.html" }), try burin.web_app.renderHtml(shell, buf));
        try self.write(try self.join(&.{ to, "burin_app.css" }), try burin.web_app.renderCss(shell, buf));
        self.version = "of this commit";
    }

    fn work(self: *Stage, comptime step: fn (*Stage) anyerror!void) void {
        step(self) catch |err| {
            std.debug.print("{s}: {t}\n", .{ self.name, err });
            self.failure = err;
        };
    }
};

fn lockedVersion(lock: []const u8, package: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, lock, '\n');
    while (lines.next()) |line| {
        const name = quoted(line, "name = ") orelse continue;
        if (!std.mem.eql(u8, name, package)) continue;
        return quoted(lines.next() orelse return null, "version = ");
    }
    return null;
}

fn quoted(line: []const u8, key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, key)) return null;
    return std.mem.trim(u8, line[key.len..], "\"\r ");
}

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const cwd = try std.process.currentPathAlloc(io, arena);
    var paths: Paths = .{};
    const args = try init.minimal.args.toSlice(arena);
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        inline for (comptime std.meta.fieldNames(Paths)) |name| {
            if (std.mem.eql(u8, args[i], "--" ++ name)) {
                @field(paths, name) = try std.fs.path.resolve(arena, &.{ cwd, args[i + 1] });
                break;
            }
        } else return error.UnknownArgument;
    }
    try Dir.cwd().createDirPath(io, paths.work);

    // Everybody's own work, so that the slowest build is all there is to wait for.
    const steps = .{
        .{ "vanillajs", Stage.vanillajs }, .{ "solid", Stage.solid },        .{ "svelte", Stage.svelte },            .{ "dioxus", Stage.dioxus },
        .{ "bloodweb", Stage.bloodweb },   .{ "burin-dom", Stage.burinDom }, .{ "burin-canvas", Stage.burinCanvas },
    };
    var stages: [steps.len]Stage = undefined;
    var arenas: [steps.len]std.heap.ArenaAllocator = undefined;
    var threads: [steps.len]std.Thread = undefined;
    inline for (steps, 0..) |step, n| {
        arenas[n] = .init(std.heap.smp_allocator);
        stages[n] = .{ .arena = arenas[n].allocator(), .io = io, .environ = init.environ_map, .paths = &paths, .name = step[0] };
        threads[n] = try .spawn(.{}, Stage.work, .{ &stages[n], step[1] });
    }
    for (&threads) |thread| thread.join();
    defer for (&arenas) |*each| each.deinit();
    for (&stages) |*stage| if (stage.failure != null) return 1;

    // The style sheet that upstream gives to all of them.
    try stages[0].copy(try stages[0].join(&.{ paths.krausest, "css" }), try stages[0].join(&.{ paths.out, "css" }));
    var versions: std.json.ObjectMap = .empty;
    for (&stages) |*stage| try versions.put(arena, stage.name, .{ .string = stage.version });
    try stages[0].write(try stages[0].join(&.{ paths.out, "versions.json" }), try std.json.Stringify.valueAlloc(arena, std.json.Value{ .object = versions }, .{ .whitespace = .indent_2 }));
    return 0;
}
