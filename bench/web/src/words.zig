//! Puts other words into the sources of the targets, for the rows that are not ASCII.

const std = @import("std");
const labels = @import("labels.zig");
const Allocator = std.mem.Allocator;

pub const Error = error{WordCount} || Allocator.Error;

/// The source of an upstream implementation with each word replaced. Every word has to be in it
/// as a string literal, just as often as upstream lists it. Anything else means that the source
/// is not what this was written for, so there is no guessing.
pub fn replaceAll(arena: Allocator, source: []const u8) Error![]const u8 {
    var text = source;
    inline for (.{
        .{ &labels.adjectives, &labels.adjectives_utf8 },
        .{ &labels.colours, &labels.colours_utf8 },
        .{ &labels.nouns, &labels.nouns_utf8 },
    }) |pair| for (pair[0], pair[1], 0..) |word, other, i| {
        const times = count(pair[0], word);
        if (count(pair[0][0..i], word) > 0) continue;
        text = try replaceWord(arena, text, word, other, times);
    };
    return text;
}

fn count(list: []const []const u8, word: []const u8) usize {
    var found: usize = 0;
    for (list) |other| found += @intFromBool(std.mem.eql(u8, other, word));
    return found;
}

/// Only literals in a list count, which a comma or the end of the list follows. Upstream also has
/// `getElementsByTagName("table")`.
fn replaceWord(arena: Allocator, source: []const u8, word: []const u8, other: []const u8, times: usize) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = source;
    var found: usize = 0;
    while (std.mem.find(u8, rest, word)) |start| {
        const end = start + word.len;
        const is_literal = start > 0 and end < rest.len and (rest[start - 1] == '"' or rest[start - 1] == '\'') and rest[end] == rest[start - 1];
        const next = if (is_literal) std.mem.findNonePos(u8, rest, end + 1, " \t\r\n") else null;
        const is_listed = if (next) |at| rest[at] == ',' or rest[at] == ']' else false;
        try out.appendSlice(arena, rest[0..start]);
        try out.appendSlice(arena, if (is_listed) other else word);
        found += @intFromBool(is_listed);
        rest = rest[end..];
    }
    try out.appendSlice(arena, rest);
    if (found != times) return error.WordCount;
    return out.items;
}

const testing = std.testing;

fn sourceOf(arena: Allocator, quote: u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    for ([_][]const []const u8{ &labels.adjectives, &labels.colours, &labels.nouns }) |list| {
        try w.writeAll("list = [");
        for (list) |word| try w.print("{c}{s}{c}, ", .{ quote, word, quote });
        try w.writeAll("];\n");
    }
    try w.writeAll("find(\"table\"); class=\"table table-hover\" // a big table\n");
    return out.written();
}

test "all words are replaced and nothing else" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ("\"'") |quote| {
        const source = try sourceOf(arena, quote);
        const text = try replaceAll(arena, source);
        for ([_][]const []const u8{ &labels.adjectives_utf8, &labels.colours_utf8, &labels.nouns_utf8 }) |list| for (list) |word| {
            try testing.expect(std.mem.find(u8, text, try std.fmt.allocPrint(arena, "{c}{s}{c}", .{ quote, word, quote })) != null);
        };
        try testing.expect(std.mem.endsWith(u8, text, "find(\"table\"); class=\"table table-hover\" // a big table\n"));
        try testing.expect(std.mem.find(u8, text, try std.fmt.allocPrint(arena, "{c}pretty{c}", .{ quote, quote })) == null);
    }
}

test "a source with a word missing, or once more than expected, is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source = try sourceOf(arena, '"');
    try testing.expectError(error.WordCount, replaceAll(arena, try std.mem.concat(arena, u8, &.{ source, "[\"desk\"]" })));
    try testing.expectError(error.WordCount, replaceAll(arena, try std.mem.replaceOwned(u8, arena, source, "\"desk\"", "\"desks\"")));
    // Upstream has this one twice.
    try testing.expectError(error.WordCount, replaceAll(arena, try std.mem.concat(arena, u8, &.{ source, "'brown'," })));
}
