//! Image codecs for Burin: PNG and JPEG decoding, PNG encoding, `data:` URIs and `object-fit`
//! placement. This module imports only `std`, allocates only from the allocator it is given (or
//! works in the caller's buffers) and makes no system calls. `Limits` bounds every decoder.

pub const surface = @import("surface.zig");
pub const probe = @import("probe.zig");
pub const png = @import("png.zig");
pub const png_encode = @import("png_encode.zig");
pub const jpeg = @import("jpeg.zig");
pub const image = @import("image.zig");
pub const image_fit = @import("image_fit.zig");

pub const AlphaMode = surface.AlphaMode;
pub const Limits = surface.Limits;
pub const RgbaSurface = surface.RgbaSurface;

pub const Format = probe.Format;
pub const ImageHeader = probe.ImageHeader;
pub const probeHeader = probe.probeHeader;

pub const decodePng = png.decode;
pub const decodePngInto = png.decodeInto;
pub const encodePng = png_encode.encodeRgba;
pub const encodePngInto = png_encode.encodeRgbaInto;
pub const encodedPngLen = png_encode.encodedLen;

pub const decodeJpeg = jpeg.decode;
pub const decodeJpegInto = jpeg.decodeInto;

pub const decodeImage = image.decodeImage;
pub const decodeImageWithAlpha = image.decodeImageWithAlpha;
pub const decodeDataUri = image.decodeDataUri;
pub const decodeDataUriWithAlpha = image.decodeDataUriWithAlpha;

pub const ImageRendering = image_fit.ImageRendering;
pub const ObjectFit = image_fit.ObjectFit;
pub const Position2D = image_fit.Position2D;
pub const Rect = image_fit.Rect;
pub const placeObjectFit = image_fit.placeObjectFit;

test {
    _ = surface;
    _ = probe;
    _ = png;
    _ = png_encode;
    _ = jpeg;
    _ = image;
    _ = image_fit;
    _ = @import("test_support.zig");
    _ = @import("jpeg_fixtures.zig");
    _ = @import("png_tests.zig");
    _ = @import("png_encode_tests.zig");
    _ = @import("jpeg_tests.zig");
    _ = @import("image_tests.zig");
    _ = @import("fit_tests.zig");
    _ = @import("robustness_tests.zig");
}
