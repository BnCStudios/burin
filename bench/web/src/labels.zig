//! Row labels. Freestanding, because the Burin entries compile it to WebAssembly as well.
//!
//! Upstream picks words with `Math.random()`. Here every page draws them from the same seeded
//! generator, so that all targets show the same rows and the driver can predict each of them.

const std = @import("std");

pub const seed: u32 = 0x5EED_2026;

pub const Variant = enum { ascii, utf8 };

/// The words of upstream, in its order.
pub const adjectives = [25][]const u8{
    "pretty", "large", "big",     "small", "tall", "short",     "long",     "handsome",  "plain",       "quaint", "clean",     "elegant", "easy",
    "angry",  "crazy", "helpful", "mushy", "odd",  "unsightly", "adorable", "important", "inexpensive", "cheap",  "expensive", "fancy",
};
pub const colours = [11][]const u8{ "red", "yellow", "blue", "green", "pink", "brown", "purple", "brown", "white", "black", "orange" };
pub const nouns = [13][]const u8{ "table", "chair", "house", "bbq", "desk", "car", "pony", "cookie", "sandwich", "burger", "pizza", "mouse", "keyboard" };

/// Word for word in place of those above: two, three and four byte sequences, and right to left.
pub const adjectives_utf8 = [25][]const u8{
    "hübsch",
    "größer",
    "μεγάλο",
    "маленький",
    "høy",
    "krátký",
    "długi",
    "красивый",
    "prostý",
    "причудливый",
    "きれい",
    "élégant",
    "簡単",
    "怒った",
    "šílený",
    "полезный",
    "柔らかい",
    "奇妙な",
    "уродливый",
    "קטן",
    "важный",
    "недорогой",
    "안녕",
    "дорогой",
    "çok şık",
};
pub const colours_utf8 = [11][]const u8{ "красный", "κίτρινο", "青い", "zelená", "różowy", "коричневый", "紫色", "коричневый", "أبيض", "czarny🖤", "オレンジ" };
pub const nouns_utf8 = [13][]const u8{ "τραπέζι", "стул", "家🏠", "grill🔥", "机", "автомобиль", "小馬", "печенье🍪", "샌드위치", "버거🍔", "пицца", "мышь", "ħàĸļăвіатура" };

pub const suffix = " !!!";
/// Upstream's longest label with ten suffixes, and any of the words above, fit well inside this.
pub const max_len = 160;

/// Every draw is `(k + 0.25) / 1000` with a whole `k`. Upstream's JavaScript rounds a thousand
/// times that and its Rust cuts it off, and only for such numbers do both get the same `k`.
pub const Random = struct {
    state: u32 = seed,

    pub fn next(self: *Random) u32 {
        self.state = self.state *% 1664525 +% 1013904223;
        return (self.state >> 8) % 1000;
    }
};

/// Which words a label has, and how many times it was updated.
pub const Label = struct {
    adjective: u8,
    colour: u8,
    noun: u8,
    updates: u8 = 0,

    pub fn draw(random: *Random) Label {
        const adjective = random.next() % adjectives.len;
        const colour = random.next() % colours.len;
        const noun = random.next() % nouns.len;
        return .{ .adjective = @intCast(adjective), .colour = @intCast(colour), .noun = @intCast(noun) };
    }

    pub fn write(self: Label, variant: Variant, out: *[max_len]u8) []const u8 {
        const words = switch (variant) {
            .ascii => .{ adjectives[self.adjective], colours[self.colour], nouns[self.noun] },
            .utf8 => .{ adjectives_utf8[self.adjective], colours_utf8[self.colour], nouns_utf8[self.noun] },
        };
        var len: usize = 0;
        inline for (words, 0..) |word, i| {
            if (i > 0) {
                out[len] = ' ';
                len += 1;
            }
            @memcpy(out[len..][0..word.len], word);
            len += word.len;
        }
        for (0..self.updates) |_| {
            @memcpy(out[len..][0..suffix.len], suffix);
            len += suffix.len;
        }
        return out[0..len];
    }
};

/// A label as a string of its own, which is what the other targets keep for each row.
pub const Text = struct {
    bytes: []u8,

    pub fn draw(gpa: std.mem.Allocator, random: *Random, variant: Variant) std.mem.Allocator.Error!Text {
        var buf: [max_len]u8 = undefined;
        return .{ .bytes = try gpa.dupe(u8, Label.draw(random).write(variant, &buf)) };
    }

    pub fn deinit(self: *Text, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
        self.* = undefined;
    }

    pub fn update(self: *Text, gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
        const len = self.bytes.len;
        self.bytes = try gpa.realloc(self.bytes, len + suffix.len);
        @memcpy(self.bytes[len..], suffix);
    }
};

const testing = std.testing;

test "every page can draw the same words" {
    var random: Random = .{};
    var seen: [1000]bool = @splat(false);
    for (0..100_000) |_| {
        const k = random.next();
        seen[k] = true;
        const drawn = (@as(f64, @floatFromInt(k)) + 0.25) / 1000.0;
        try testing.expectEqual(k, @as(u32, @intFromFloat(@round(drawn * 1000.0))));
        try testing.expectEqual(k, @as(u32, @intFromFloat(drawn * 1000.0)));
    }
    try testing.expect(std.mem.findScalar(bool, &seen, false) == null);
}

test "a label has its three words and one suffix for each update" {
    var buf: [max_len]u8 = undefined;
    const label: Label = .{ .adjective = 0, .colour = 1, .noun = 12, .updates = 2 };
    try testing.expectEqualStrings("pretty yellow keyboard !!! !!!", label.write(.ascii, &buf));
    try testing.expectEqualStrings("hübsch κίτρινο ħàĸļăвіатура !!! !!!", label.write(.utf8, &buf));
}

test "a label of its own reads like the one that the driver expects" {
    for (std.enums.values(Variant)) |variant| {
        var random: Random = .{};
        var other: Random = .{};
        for (0..50) |_| {
            var text: Text = try .draw(testing.allocator, &random, variant);
            defer text.deinit(testing.allocator);
            var label: Label = .draw(&other);
            var buf: [max_len]u8 = undefined;
            for (0..3) |_| {
                try testing.expectEqualStrings(label.write(variant, &buf), text.bytes);
                try text.update(testing.allocator);
                label.updates += 1;
            }
        }
    }
}

test "the other words are valid, not ASCII, and safe inside a string literal" {
    const lists = .{ .{ &adjectives, &adjectives_utf8 }, .{ &colours, &colours_utf8 }, .{ &nouns, &nouns_utf8 } };
    inline for (lists) |pair| for (pair[0], pair[1], 0..) |plain, word, i| {
        try testing.expect(std.unicode.utf8ValidateSlice(word));
        try testing.expect(for (word) |byte| {
            if (byte >= 0x80) break true;
        } else false);
        try testing.expect(std.mem.findAny(u8, word, "\"'`\\") == null);
        // A word that upstream has twice needs the same replacement both times.
        for (pair[0][0..i], pair[1][0..i]) |other, other_word| {
            try testing.expectEqual(std.mem.eql(u8, plain, other), std.mem.eql(u8, word, other_word));
        }
    };
}

test "labels with ten updates fit into a Burin patch and the buffer" {
    var buf: [max_len]u8 = undefined;
    var longest: usize = 0;
    for (0..adjectives.len) |a| for (0..colours.len) |c| for (0..nouns.len) |n| {
        const label: Label = .{ .adjective = @intCast(a), .colour = @intCast(c), .noun = @intCast(n), .updates = 10 };
        longest = @max(longest, label.write(.ascii, &buf).len);
        // The non-ASCII rows are only ever updated up to four times.
        const other: Label = .{ .adjective = label.adjective, .colour = label.colour, .noun = label.noun, .updates = 4 };
        longest = @max(longest, other.write(.utf8, &buf).len);
    };
    try testing.expect(longest <= 92);
}
