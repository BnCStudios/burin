//! Boxes as Chrome paints them: round corners, borders, blurred shadows and gradients, into RGBA
//! pixels that the caller owns. This CPU painter imports only `std`; `cpu_raster` and `fx` do not
//! use it.
//!
//! Start with `Canvas.init`, then `paintBox` for a whole box, or `fillBox`, `strokeBorder`,
//! `paintOuterShadow`, `paintInsetShadow` and `fillGradient` for its parts. Boxes, radii and stops
//! that make no sense paint nothing; only memory and `max_mask_pixels` can make painting fail.
//!
//! Only what is `pub` here is for other modules. It takes any argument: the files behind it, which
//! have requirements, are not reachable.
//!
//! Files derived from Skia say so; its licence is in skia.LICENSE.

const geometry = @import("geometry.zig");
const canvas = @import("canvas.zig");
const corner_radii = @import("corner_radii.zig");
const box_shadow = @import("box_shadow.zig");
const gradient = @import("gradient.zig");
const linear_gradient = @import("linear_gradient.zig");
const radial_gradient = @import("radial_gradient.zig");
const gradient_stops = @import("gradient_stops.zig");
const value_tokens = @import("value_tokens.zig");
const paint_box = @import("paint_box.zig");
const paint_fill = @import("paint_fill.zig");
const paint_gradient = @import("paint_gradient.zig");
const paint_border = @import("paint_border.zig");
const paint_shadow = @import("paint_shadow.zig");

pub const Canvas = canvas.Canvas;
pub const Error = geometry.Error;
pub const max_mask_pixels = geometry.max_mask_pixels;

pub const Rect = geometry.Rect;
pub const Color = geometry.Color;
pub const BorderWidths = geometry.BorderWidths;
pub const IntClip = geometry.IntClip;

pub const CornerRadiiSpec = corner_radii.CornerRadiiSpec;
pub const CornerSpec = corner_radii.CornerSpec;
pub const RadiusDim = corner_radii.RadiusDim;
pub const ResolvedCornerRadii = corner_radii.ResolvedCornerRadii;
pub const BoxShadow = box_shadow.BoxShadow;
pub const max_shadows = box_shadow.max_shadows_per_node;

pub const Gradient = gradient.Gradient;
pub const LinearGradient = linear_gradient.LinearGradient;
pub const LinearDirection = linear_gradient.Direction;
pub const RadialGradient = radial_gradient.RadialGradient;
pub const RadialShape = radial_gradient.RadialShape;
pub const RadialSize = radial_gradient.RadialSize;
pub const RadialPosition = radial_gradient.PositionDim;
pub const ColorStop = gradient_stops.ColorStop;
pub const StopPosition = gradient_stops.StopPosition;
pub const StopsError = gradient_stops.StopsError;
pub const max_stops = gradient_stops.max_stops;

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
    _ = @import("named_colors.zig");
    _ = paint_box;
    _ = paint_fill;
    _ = paint_gradient;
    _ = paint_border;
    _ = paint_shadow;
    _ = @import("aa_edge.zig");
    _ = @import("aa_trapezoid.zig");
    _ = @import("aa_convex.zig");
    _ = @import("aa_path.zig");
    _ = @import("aa_fill.zig");
    _ = @import("shape_mask.zig");
    _ = @import("box_sdf.zig");
    _ = @import("box_ring.zig");
    _ = @import("hairline.zig");
    _ = @import("blur_mask.zig");
    _ = @import("shadow_mask.zig");
    _ = @import("folded_mask.zig");
    _ = @import("pixel_ops.zig");
    _ = @import("blend_mode.zig");
    _ = @import("gradient_shader.zig");
    _ = @import("test_cases.zig");
    _ = @import("test_picture.zig");
    _ = @import("coverage_tests.zig");
    _ = @import("shadow_tests.zig");
    _ = @import("gradient_tests.zig");
    _ = @import("value_tests.zig");
    _ = @import("paint_tests.zig");
    _ = @import("api_tests.zig");
}
