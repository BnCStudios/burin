//! Boxes with the hash of what they must look like. The hashes were not made
//! here: `chrome` ones are of pictures that Chrome made of the boxes, the
//! others of what the browser package gives that these files come from.

const std = @import("std");

/// A box of 56 by 50 pixels at (10, 10) on 80 by 80 white pixels.
pub const Sheet = struct {
    radius: []const u8 = "0",
    border: f32 = 0,
    color: []const u8 = "black",
    background: ?[]const u8 = null,
    gradient: ?[]const u8 = null,
    shadow: []const u8 = "none",
    from: enum { chrome, browser } = .chrome,
    hash: u64,
};

pub const sheets = borders ++ shadows ++ inset_shadows ++ gradients ++ fractions ++ ellipses;

pub const borders = [_]Sheet{
    .{ .border = 1, .color = "gray", .radius = "4px", .hash = 0xd062d4b1fd31f1e5 },
    .{ .border = 1, .color = "#1a73e8", .radius = "8px", .background = "#eef", .hash = 0x3c5cdee3bc6024d1 },
    .{ .border = 1, .color = "rgba(0,0,0,.12)", .radius = "12px", .hash = 0xf4470912efb8c295 },
    .{ .border = 1, .color = "black", .radius = "25px", .hash = 0x38577e1caa62187e },
    .{ .border = 1, .color = "#c00", .radius = "2px 6px 10px 0", .hash = 0xb525220bd047eef2 },
    .{ .border = 2, .color = "gray", .radius = "4px", .hash = 0xafc92b0e15c7e90f },
    .{ .border = 2, .color = "#1a73e8", .radius = "12px", .hash = 0xfa0ee28dba5f6858 },
    .{ .border = 3, .color = "#090", .radius = "6px", .hash = 0x1033ba1ac37e2fbf },
    .{ .border = 1, .color = "gray", .radius = "10px/5px", .hash = 0xdb82b5640983b0a4 },
    .{ .border = 2, .color = "rgba(0,0,0,.3)", .radius = "20px", .hash = 0x6a780d81ce0ac701 },
    .{ .border = 4, .color = "#c60", .radius = "8px", .hash = 0x013a83cc7a724b27 },
    .{ .border = 1, .color = "gray", .radius = "1px", .hash = 0x192ec75624306e65 },
};

pub const shadows = [_]Sheet{
    .{ .radius = "4px", .shadow = "0 1px 2px rgba(0,0,0,.3)", .hash = 0x42314708616c9f55 },
    .{ .background = "#fff", .radius = "8px", .shadow = "0 1px 3px rgba(0,0,0,.24)", .hash = 0xf5226cef0cc6c482 },
    .{ .background = "#fff", .shadow = "0 2px 4px rgba(0,0,0,.2)", .from = .browser, .hash = 0x05cdfe16be317a0d },
    .{ .background = "#fff", .radius = "8px", .shadow = "0 4px 12px rgba(0,0,0,.15)", .hash = 0xa0af27c862b2bc38 },
    .{ .shadow = "4px 4px 4px rgba(0,0,0,.2)", .hash = 0xb3b2c869324580e8 },
    .{ .radius = "6px", .shadow = "0 0 0 3px rgba(26,115,232,.4)", .hash = 0x8ae20325ac1af0ed },
    .{ .radius = "25px", .background = "#eee", .shadow = "0 2px 6px #888", .hash = 0x1b7fdc623ece666c },
    .{ .background = "#fff", .radius = "4px", .shadow = "0 1px 3px 1px rgba(60,64,67,.15),0 1px 2px 0 rgba(60,64,67,.3)", .from = .browser, .hash = 0x10b0fb6f1a60e3b1 },
    .{ .radius = "3px", .shadow = "2px 3px 5px 4px #369", .from = .browser, .hash = 0xd7956e835f3ee916 },
    .{ .shadow = "0 0 1px black", .hash = 0x14c9b0e536238485 },
    .{ .background = "#fff", .shadow = "0 0 0 1px #ccc", .hash = 0xd861542fa3a91445 },
    .{ .radius = "10px", .shadow = "3px 3px 0 #f90", .hash = 0xc059fd4e2f1ebe37 },
};

pub const inset_shadows = [_]Sheet{
    .{ .shadow = "inset 0 1px 2px rgba(0,0,0,.3)", .hash = 0xd4b476ff8678d27d },
    .{ .radius = "4px", .shadow = "inset 0 1px 2px rgba(0,0,0,.3)", .hash = 0x7b9ff577b28e9965 },
    .{ .border = 1, .color = "#ccc", .radius = "4px", .shadow = "inset 0 1px 3px #ddd", .hash = 0x40cf52e07b6ca84d },
    .{ .radius = "8px", .shadow = "inset 0 0 10px #000", .hash = 0xe9568d0805385b45 },
    .{ .shadow = "inset 0 0 0 2px #1a73e8", .hash = 0x14d74736e86863c5 },
    .{ .radius = "8px", .shadow = "inset 0 0 0 2px #1a73e8", .from = .browser, .hash = 0x463e7d54d30784ba },
    .{ .radius = "8px", .background = "#eef", .shadow = "inset 3px 3px 6px 2px rgba(0,0,0,.4)", .from = .browser, .hash = 0x2689c2620ed62e47 },
    .{ .shadow = "inset 0 -3px 0 #c00", .hash = 0x63b622d0e7a3c485 },
    .{ .shadow = "inset 0 0 6px 3px #393", .hash = 0x53443a2014b4bc35 },
    .{ .radius = "25px", .shadow = "inset 0 2px 4px #555", .hash = 0x4854c1556d3ba6f0 },
    .{ .shadow = "0 1px 1px rgba(0,0,0,.3)", .from = .browser, .hash = 0x0c5eb5f932edc725 },
    .{ .radius = "8px", .shadow = "0 10px 20px -8px #000", .hash = 0xaddfead8eb80c9f7 },
};

/// Directions that need no sine, which is not the same on every system.
pub const gradients = [_]Sheet{
    .{ .gradient = "linear-gradient(to top right, red, rgba(0,0,255,.5) 30%, #0c0 80%)", .from = .browser, .hash = 0xc9fd38a010bec05f },
    .{ .radius = "12px 4px 20px / 9px", .border = 3, .color = "rgba(0,0,0,.4)", .gradient = "repeating-linear-gradient(to bottom left, #fff 0, #fff 4px, #036 4px, #f60 11px)", .from = .browser, .hash = 0x02ee1cffdcd725cd },
    .{ .radius = "50%", .border = 2, .color = "#444", .gradient = "radial-gradient(circle at 30% 20%, #fef08a, #f97316 65%, #be123c)", .shadow = "0 4px 8px 1px rgba(15,23,42,.45), inset 2px 2px 4px rgba(255,255,255,.5)", .from = .browser, .hash = 0xe9650ef253966281 },
    .{ .background = "#ff0", .gradient = "radial-gradient(closest-side, transparent, #000 40%, transparent)", .from = .browser, .hash = 0x803467c4086accf1 },
    .{ .radius = "9px", .gradient = "repeating-radial-gradient(20px 10px at right 40px, #000, #0ff 7px)", .from = .browser, .hash = 0x7f9d91803484d117 },
    .{ .gradient = "radial-gradient(circle 0px, red, blue)", .from = .browser, .hash = 0xda96d2496182b085 },
};

/// Shadows of sharp boxes that do not start at a pixel. The browser package has other pixels here,
/// as it moves each side outwards; these hashes are of what Chrome 150 painted without a GPU.
pub const fractions = [_]Sheet{
    .{ .shadow = "0.25px 0px 8px rgba(0,0,0,.6)", .hash = 0x37268e4f0d09cc65 },
    .{ .shadow = "0px 0.75px 8px rgba(0,0,0,.6)", .hash = 0x9a5161823234d65d },
    .{ .shadow = "-0.5px -0.5px 8px rgba(0,0,0,.6)", .hash = 0x37268e4f0d09cc65 },
    .{ .shadow = "-0.75px 0.4px 8px rgba(0,0,0,.6)", .hash = 0xe5417c874d4f56bd },
    .{ .shadow = "0.25px 0 2px rgba(0,0,0,.6)", .hash = 0x54ea7e9aa9e80e95 },
    .{ .shadow = "0 0 4px 0.25px rgba(0,0,0,.6)", .hash = 0x3afe839400ec8a8d },
    .{ .shadow = "0.25px 0 16px rgba(0,0,0,.6)", .hash = 0xfe4712f852510ba0 },
    .{ .shadow = "0.75px 0 16px rgba(0,0,0,.6)", .hash = 0x8228f13d227d1d70 },
    .{ .shadow = "0.5px 0.5px 1px 0px rgba(0,0,0,.6)", .hash = 0x39b3c5fb87ff531e },
    .{ .shadow = "0.1px 0.8px 3px 0.25px rgba(0,0,0,.6)", .hash = 0x7edac6c8aada7dc3 },
    .{ .shadow = "0.75px 0.2px 5px 0.5px rgba(0,0,0,.6)", .hash = 0x51bdcb058fc16243 },
};

/// Ellipses that are higher than wide, with lengths along the horizontal radius. As above.
pub const ellipses = [_]Sheet{
    .{ .gradient = "radial-gradient(20px 80px, red 10px, blue 10px)", .hash = 0x1af762bde0f7c225 },
    .{ .gradient = "repeating-radial-gradient(10px 40px, #000 0, #000 3px, #fff 3px, #fff 6px)", .hash = 0x73498310e8760eb5 },
};

/// The radii are x and y for each corner, clockwise from the top left.
pub const Ring = struct { rect: [4]f32, radii: [8]f32, widths: [4]f32, hash: u64 };

pub const rings = [_]Ring{
    .{ .rect = .{ 0, 0, 56, 50 }, .radii = .{ 8, 8, 8, 8, 8, 8, 8, 8 }, .widths = .{ 4, 4, 4, 4 }, .hash = 0x6aacffd8fa3463bd },
    .{ .rect = .{ -7, 3, 300, 220 }, .radii = .{ 40, 40, 20, 20, 60, 60, 0, 0 }, .widths = .{ 10, 10, 10, 10 }, .hash = 0x7d476bc8c3c25fc2 },
    .{ .rect = .{ 5, 5, 120, 90 }, .radii = .{ 30, 12, 8, 40, 25, 25, 50, 9 }, .widths = .{ 1, 7, 12, 3 }, .hash = 0x69b99f92c44bcebf },
    .{ .rect = .{ 0, 0, 30, 24 }, .radii = .{ 6, 9, 6, 9, 6, 9, 6, 9 }, .widths = .{ 2, 5, 0, 1 }, .hash = 0x90c681b2a062be0b },
    .{ .rect = .{ 0.25, 0.5, 90.5, 70.25 }, .radii = .{ 35, 35, 35, 35, 35, 35, 35, 35 }, .widths = .{ 2.5, 2.5, 2.5, 2.5 }, .hash = 0x67692d123eed3073 },
};

/// `hole` is null for the shadow outside of `rect`, else what it leaves open.
pub const Blurred = struct { rect: [4]f32, hole: ?[4]f32 = null, radii: [8]f32 = @splat(0), sigma: f32, hash: u64 };

pub const blurred = [_]Blurred{
    .{ .rect = .{ 20, 20, 40, 30 }, .sigma = 1, .hash = 0xc6ca50218d3a454e },
    .{ .rect = .{ 20, 20, 12, 90 }, .sigma = 6, .hash = 0x5165bd966620fd31 },
    .{ .rect = .{ 20, 20, 100, 80 }, .radii = .{ 10, 10, 20, 20, 30, 15, 5, 25 }, .sigma = 0.8, .hash = 0xac3ce52f866d96c5 },
    .{ .rect = .{ 20, 20, 100, 80 }, .radii = .{ 10, 10, 20, 20, 30, 15, 5, 25 }, .sigma = 2, .hash = 0x9963348bdaacfa4f },
    .{ .rect = .{ 30, 30, 90, 70 }, .radii = @splat(35), .sigma = 9.5, .hash = 0xc0b8b4a9b5c09177 },
    .{ .rect = .{ 0, 0, 110, 90 }, .hole = .{ 13, 9, 80, 70 }, .radii = @splat(12), .sigma = 3, .hash = 0x11cce7ccc7d21b1d },
    .{ .rect = .{ 0, 0, 110, 90 }, .hole = .{ 13, 9, 80, 70 }, .sigma = 1.5, .hash = 0x7d969b063a1a3ea7 },
};

pub fn hash(bytes: []const u8) u64 {
    return std.hash.Fnv1a_64.hash(bytes);
}
