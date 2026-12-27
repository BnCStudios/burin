//! Boxes as Chrome paints them: round corners, borders, blurred shadows and
//! gradients, into RGBA pixels that the caller owns. This module imports only
//! `std`. It is a CPU painter of its own; `cpu_raster` and `fx` do not use it.
//!
//! Start with `Canvas.init`, then `paintBox` for a whole box, or `fillBox`,
//! `strokeBorder`, `paintOuterShadow`, `paintInsetShadow` and `fillGradient`
//! for its parts. Boxes, radii and stops that make no sense paint nothing;
//! only memory and `max_mask_pixels` can make painting fail.
//!
//! Module map
//! - geometry: boxes, colours, border widths, pixel areas. canvas: the caller's pixels.
//! - corner_radii: radii as written and in pixels, scaled down where they overlap.
//!   box_shadow: a shadow. gradient with linear_gradient, radial_gradient and gradient_stops.
//!   Each has a parser for its CSS value; value_tokens and named_colors: lengths and colours.
//! - paint_box: a whole box. paint_fill, paint_gradient, paint_border, paint_shadow: its parts.
//! - aa_edge, aa_trapezoid, aa_convex, aa_path: exact coverage of lines and curves, as Skia
//!   has it. aa_fill: of a rounded box. shape_mask: the same, stored. box_sdf: distances, for
//!   boxes too large for these.
//! - box_ring, hairline: rounded borders. blur_mask, shadow_mask: blurred coverage.
//!   folded_mask: a mask with one line for its middle.
//! - pixel_ops, blend_mode: colour arithmetic. gradient_shader: gradient colours with dither.
//!
//! Files derived from Skia say so; its licence is in skia.LICENSE.

pub const geometry = @import("geometry.zig");
pub const canvas = @import("canvas.zig");
pub const corner_radii = @import("corner_radii.zig");
pub const box_shadow = @import("box_shadow.zig");
pub const gradient = @import("gradient.zig");
pub const linear_gradient = @import("linear_gradient.zig");
pub const radial_gradient = @import("radial_gradient.zig");
pub const gradient_stops = @import("gradient_stops.zig");
pub const value_tokens = @import("value_tokens.zig");
pub const named_colors = @import("named_colors.zig");
pub const paint_box = @import("paint_box.zig");
pub const paint_fill = @import("paint_fill.zig");
pub const paint_gradient = @import("paint_gradient.zig");
pub const paint_border = @import("paint_border.zig");
pub const paint_shadow = @import("paint_shadow.zig");
pub const aa_edge = @import("aa_edge.zig");
pub const aa_trapezoid = @import("aa_trapezoid.zig");
pub const aa_convex = @import("aa_convex.zig");
pub const aa_path = @import("aa_path.zig");
pub const aa_fill = @import("aa_fill.zig");
pub const shape_mask = @import("shape_mask.zig");
pub const box_sdf = @import("box_sdf.zig");
pub const box_ring = @import("box_ring.zig");
pub const hairline = @import("hairline.zig");
pub const blur_mask = @import("blur_mask.zig");
pub const shadow_mask = @import("shadow_mask.zig");
pub const folded_mask = @import("folded_mask.zig");
pub const pixel_ops = @import("pixel_ops.zig");
pub const blend_mode = @import("blend_mode.zig");
pub const gradient_shader = @import("gradient_shader.zig");

pub const max_mask_pixels = geometry.max_mask_pixels;
pub const Error = geometry.Error;
pub const Rect = geometry.Rect;
pub const Color = geometry.Color;
pub const BorderWidths = geometry.BorderWidths;
pub const IntClip = geometry.IntClip;
pub const Canvas = canvas.Canvas;

pub const CornerRadiiSpec = corner_radii.CornerRadiiSpec;
pub const ResolvedCornerRadii = corner_radii.ResolvedCornerRadii;
pub const BoxShadow = box_shadow.BoxShadow;
pub const Gradient = gradient.Gradient;
pub const LinearGradient = linear_gradient.LinearGradient;
pub const RadialGradient = radial_gradient.RadialGradient;
pub const ColorStop = gradient_stops.ColorStop;
pub const LengthContext = value_tokens.LengthContext;

pub const parseBorderRadius = corner_radii.parseBorderRadiusShorthand;
pub const parseBoxShadow = box_shadow.parseBoxShadow;
pub const parseGradient = gradient.parseGradient;
pub const parseColor = value_tokens.parseColor;

pub const Options = paint_fill.Options;
pub const Box = paint_box.Box;
pub const paintBox = paint_box.paintBox;
pub const fillBox = paint_fill.fillBox;
pub const fillGradient = paint_gradient.fillGradient;
pub const strokeBorder = paint_border.strokeBorder;
pub const paintOuterShadow = paint_shadow.paintOuterShadow;
pub const paintInsetShadow = paint_shadow.paintInsetShadow;

test {
    _ = geometry;
    _ = canvas;
    _ = corner_radii;
    _ = box_shadow;
    _ = gradient;
    _ = linear_gradient;
    _ = radial_gradient;
    _ = gradient_stops;
    _ = value_tokens;
    _ = named_colors;
    _ = paint_box;
    _ = paint_fill;
    _ = paint_gradient;
    _ = paint_border;
    _ = paint_shadow;
    _ = aa_edge;
    _ = aa_trapezoid;
    _ = aa_convex;
    _ = aa_path;
    _ = aa_fill;
    _ = shape_mask;
    _ = box_sdf;
    _ = box_ring;
    _ = hairline;
    _ = blur_mask;
    _ = shadow_mask;
    _ = folded_mask;
    _ = pixel_ops;
    _ = blend_mode;
    _ = gradient_shader;
    _ = @import("test_cases.zig");
    _ = @import("test_picture.zig");
    _ = @import("coverage_tests.zig");
    _ = @import("shadow_tests.zig");
    _ = @import("gradient_tests.zig");
    _ = @import("value_tests.zig");
    _ = @import("paint_tests.zig");
}
