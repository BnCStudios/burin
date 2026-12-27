//! SVG images: a bounded parser and software rasterizer into straight-alpha
//! RGBA8888. This module imports only `std`. It is separate from
//! `svg_export.zig`, which writes SVG for a Burin draw list.
//!
//! Module map
//! - xml: the XML reader.
//! - svg: the document, limits, presentation attributes, colors and gradients.
//! - path: path data and the outlines of shapes. transform: matrices.
//! - raster: the tree walk, fills and clips. stroke: stroke outlines.
//! - gradient_paint: gradient colors. trig: sine, cosine and tangent without libm.
//! - tests, path_tests, render_tests, parse_tests, hostile_tests: tests.
//! - fixtures and hash_tests: documents with the hashes of their pixels.
//!
//! Every input is bounded by `Limits`. Hostile input ends in a picture or an error.

const std = @import("std");
const stroke = @import("stroke.zig");
const gradient_paint = @import("gradient_paint.zig");
const trig = @import("trig.zig");

pub const xml = @import("xml.zig");
pub const transform = @import("transform.zig");
pub const path = @import("path.zig");
pub const svg = @import("svg.zig");
pub const raster = @import("raster.zig");

pub const Limits = svg.Limits;
pub const SvgError = svg.SvgError;
pub const Color = svg.Color;
pub const Document = svg.Document;
pub const Image = raster.Image;
pub const parseDocument = svg.parseDocument;
pub const render = raster.render;

/// Parses and renders in one step. A null `width` or `height` takes the
/// document's own size. The caller frees the image with `deinit`.
pub fn renderSvg(
    allocator: std.mem.Allocator,
    source: []const u8,
    width: ?u32,
    height: ?u32,
    limits: Limits,
) SvgError!Image {
    var doc = try svg.parseDocument(allocator, source, limits);
    defer doc.deinit();
    return raster.render(allocator, &doc, width, height, limits);
}

test {
    _ = xml;
    _ = transform;
    _ = path;
    _ = svg;
    _ = raster;
    _ = stroke;
    _ = gradient_paint;
    _ = trig;
    _ = @import("tests.zig");
    _ = @import("path_tests.zig");
    _ = @import("render_tests.zig");
    _ = @import("parse_tests.zig");
    _ = @import("hostile_tests.zig");
    _ = @import("fixtures.zig");
    _ = @import("hash_tests.zig");
}
