//! The web benchmark, apart from Burin's own build because it needs the network, a browser and
//! the toolchains of the other frameworks. See README.md.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const labels = b.createModule(.{ .root_source_file = b.path("src/labels.zig") });
    const core = b.createModule(.{ .root_source_file = b.path("src/core.zig"), .target = host, .optimize = .safe });
    const native_burin = b.dependency("burin", .{ .target = host, .optimize = .safe, .sluice = false }).module("burin");

    const dom = [_]std.Build.LazyPath{ app(b, labels, "burin_dom", .ascii), app(b, labels, "burin_dom", .utf8) };
    const canvas = app(b, labels, "burin_canvas", .ascii);

    const stage = b.addRunArtifact(b.addExecutable(.{ .name = "stage", .root_module = b.createModule(.{
        .root_source_file = b.path("src/stage.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{ .{ .name = "core", .module = core }, .{ .name = "burin", .module = native_burin } },
    }) }));
    const inputs = [_]struct { []const u8, std.Build.LazyPath }{
        .{ "--krausest", b.dependency("krausest", .{}).path("") },
        .{ "--bindgen", b.dependency("wasm_bindgen", .{}).path("") },
        .{ "--binaryen", b.dependency("binaryen", .{}).path("") },
        .{ "--blood", b.dependency("blood", .{}).path("") },
        .{ "--blood-web", b.dependency("blood_web", .{}).path("") },
        .{ "--wasi", b.dependency("wasi_sdk", .{}).path("") },
        .{ "--apps", b.path("apps") },
        .{ "--hosts", b.path("../../hosts/web") },
    };
    for (inputs) |input| {
        stage.addArg(input[0]);
        stage.addDirectoryArg(input[1]);
    }
    const files = [_]struct { []const u8, std.Build.LazyPath }{
        .{ "--lock", b.path("dioxus.lock") }, .{ "--dom-ascii", dom[0] },
        .{ "--dom-utf8", dom[1] },            .{ "--canvas-ascii", canvas },
    };
    for (files) |file| {
        stage.addArg(file[0]);
        stage.addFileArg(file[1]);
    }
    stage.addArgs(&.{ "--work", "zig-out/work", "--out" });
    const sites = stage.addOutputDirectoryArg("sites");
    stage.setCwd(b.path("."));
    b.step("sites", "Build the pages of all targets into zig-out/sites")
        .dependOn(&b.addInstallDirectory(.{ .source_dir = sites, .install_dir = .prefix, .install_subdir = "sites" }).step);

    const driver_module = b.createModule(.{
        .root_source_file = b.path("src/driver.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{
            .{ .name = "core", .module = core },
            .{ .name = "loupe", .module = b.dependency("loupe", .{ .target = host, .optimize = .safe }).module("loupe") },
        },
    });
    const driver = b.addRunArtifact(b.addExecutable(.{ .name = "bench-web", .root_module = driver_module }));
    driver.addArg("--chrome");
    driver.addFileArg(b.dependency("chrome", .{}).path("chrome"));
    driver.addArg("--sites");
    driver.addDirectoryArg(sites);
    driver.addPassthruArgs();
    driver.setCwd(b.path("."));
    driver.stdio = .inherit;
    driver.has_side_effects = true;
    const bench = b.step("bench", "Run the benchmark and write zig-out/results/scorecard.{json,md}");
    bench.dependOn(&driver.step);
    b.default_step = bench;

    const tests = b.step("test", "Run the tests that need no browser, and compile the rest");
    tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = core })).step);
    tests.dependOn(&driver.producer.?.step);
    tests.dependOn(&stage.producer.?.step);
}

fn app(b: *std.Build, labels: *std.Build.Module, name: []const u8, variant: enum { ascii, utf8 }) std.Build.LazyPath {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    // What `burin.addApp` uses for WebAssembly unless it is told otherwise.
    const optimize: std.builtin.OptimizeMode = .fast;
    const options = b.addOptions();
    options.addOption([]const u8, "variant_name", @tagName(variant));
    const module = b.createModule(.{
        .root_source_file = b.path(b.fmt("apps/{s}.zig", .{name})),
        .target = target,
        .optimize = optimize,
        .strip = true,
        .imports = &.{
            .{ .name = "burin", .module = b.dependency("burin", .{ .target = target, .optimize = optimize }).module("burin") },
            .{ .name = "labels", .module = labels },
        },
    });
    module.addOptions("options", options);
    const exe = b.addExecutable(.{ .name = name, .root_module = module });
    exe.entry = .disabled;
    exe.rdynamic = true;
    return exe.getEmittedBin();
}
