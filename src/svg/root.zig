//! SVG images: a bounded parser and software rasterizer into straight-alpha
//! RGBA8888. This module imports `std` and the CSS color parser of `box_paint`.
//! It is separate from `svg_export.zig`, which writes SVG for a Burin draw list.
//!
//! Module map
//! - xml: the XML reader.
//! - svg: the document, limits, presentation attributes, colors and gradients.
//! - path: path data and the outlines of shapes. transform: matrices.
//! - raster: the tree walk, clip paths and group opacity. fill: polygons into pixels.
//!   layer: pixels to composite. stroke: stroke outlines and dashes. bounds: boxes.
//!   work: the budget of a render.
//! - gradient_paint: gradient colors. trig: sine, cosine and tangent without libm.
//! - tests, path_tests, render_tests, stroke_tests, group_tests, parse_tests, hostile_tests: tests.
//! - fixtures and hash_tests: documents with the hashes of their pixels.
//!
//! Every input is bounded by `Limits`. Hostile input ends in a picture or an error.
//!
//! Not supported, and ignored without an error:
//! - text, `image`, `foreignObject`, markers, patterns, masks, filters, blend modes
//!   and animation.
//! - `style` elements with their selectors, `!important`, and units that depend on
//!   a font or a window. `style` attributes work.
//! - `symbol`, `a` and `switch`: they and what is in them draw nothing.
//! - A nested `svg` is a group: its position, size and viewBox have no effect.
//! - In a clip path: `use`, groups, text, `clip-rule`, and a `clip-path` of its own
//!   or of its children. Its shapes are filled with the nonzero rule.
//! - Colors after `url()` for a missing gradient, which paints nothing, and
//!   `currentColor` in a stop, which is black.
//! - A gradient takes from the one in its `href`, but not from the next one after
//!   that. `fr` is zero.
//! - A clip path on a group without opacity clips each shape in it by itself, so
//!   that shapes on top of each other add up along an antialiased edge.
//! - `vector-effect`, `paint-order`, `pathLength`, and percentages in `stroke-width`.
//! - Dash lengths after the first sixteen.

const std = @import("std");
const stroke = @import("stroke.zig");
const gradient_paint = @import("gradient_paint.zig");
const trig = @import("trig.zig");
const bounds = @import("bounds.zig");
const fill = @import("fill.zig");
const layer = @import("layer.zig");
const work = @import("work.zig");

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
    _ = bounds;
    _ = fill;
    _ = layer;
    _ = work;
    _ = @import("tests.zig");
    _ = @import("path_tests.zig");
    _ = @import("render_tests.zig");
    _ = @import("stroke_tests.zig");
    _ = @import("group_tests.zig");
    _ = @import("parse_tests.zig");
    _ = @import("hostile_tests.zig");
    _ = @import("fixtures.zig");
    _ = @import("hash_tests.zig");
}
