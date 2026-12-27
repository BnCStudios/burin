//! Writes a new portable app from examples/templates/workspace.zig.
const std = @import("std");

const usage = "usage: zig build new-app -- PATH.zig\n";
/// Lines of the template that point at its guide, and what a new file says instead.
const header = "//! Copy the field journal and edit its layout. See workspace.md.\n";
const guide =
    \\ To move or drop them, rewrite the line after the heading
    \\/// (workspace.md lists above, below and omitted).
;
const advice =
    \\ To move or drop them, rewrite the line after the heading:
    \\/// `controls(here), .{ .column = content },` puts them above.
;

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 3 or !validName(args[2])) {
        std.debug.print(usage, .{});
        return error.InvalidArgument;
    }
    const path = args[2];
    const cwd = std.Io.Dir.cwd();
    const text = try scaffold(alloc, try cwd.readFileAlloc(init.io, args[1], alloc, .unlimited), path);
    if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(init.io, parent);
    cwd.writeFile(init.io, .{ .sub_path = path, .data = text, .flags = .{ .exclusive = true } }) catch |err| {
        if (err == error.PathAlreadyExists) std.debug.print("{s} already exists\n", .{path});
        return err;
    };
    std.debug.print(
        \\Wrote {0s}
        \\  zig build run-app  -Dapp={0s}
        \\  zig build web-app  -Dapp={0s}
        \\  zig build test-app -Dapp={0s}
        \\
    , .{path});
}

/// A leading dash is a mistyped option.
fn validName(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".zig") and std.fs.path.basename(path).len > ".zig".len and path[0] != '-' and std.mem.findAny(u8, path, "\r\n") == null;
}

fn scaffold(alloc: std.mem.Allocator, template: []const u8, path: []const u8) ![]u8 {
    if (!std.mem.startsWith(u8, template, header) or std.mem.count(u8, template, guide) != 1) return error.TemplateChanged;
    const body = try std.mem.replaceOwned(u8, alloc, template[header.len..], guide, advice);
    defer alloc.free(body);
    return std.fmt.allocPrint(alloc,
        \\//! A portable Burin app. The build command picks the target:
        \\//! zig build run-app -Dapp={0s}
        \\//! zig build web-app -Dapp={0s}
        \\//! zig build test-app -Dapp={0s}
        \\{1s}
    , .{ path, body });
}

test "a scaffold names itself and drops the template's guide" {
    const alloc = std.testing.allocator;
    const text = try scaffold(alloc, header ++ "/// Compose." ++ guide ++ "\nconst a = 1;\n", "apps/notes.zig");
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, "//! zig build run-app -Dapp=apps/notes.zig\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "puts them above.\nconst a = 1;\n"));
    try std.testing.expect(std.mem.find(u8, text, "workspace.md") == null);
    try std.testing.expectError(error.TemplateChanged, scaffold(alloc, "const a = 1;\n", "a.zig"));
}

test "only Zig files are written" {
    for ([_][]const u8{ "a.zig", "deep/b.zig" }) |path| try std.testing.expect(validName(path));
    for ([_][]const u8{ "a.html", ".zig", "--out.zig", "", "a\n.zig" }) |path| try std.testing.expect(!validName(path));
}
