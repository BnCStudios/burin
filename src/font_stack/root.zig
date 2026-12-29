//! Text from TrueType fonts as desktop browsers draw it: font selection by CSS family, weight and
//! slant, ligatures and kerning, the levels of the Unicode Bidirectional Algorithm,
//! the font's own instructions or an automatic hinter, and exact coverage masks. It imports only
//! `std`, allocates only from the allocator it is given and, but for `InstalledFonts`, makes no
//! system calls. Any bytes may be given as a font: what cannot be read draws nothing or is an error.
//!
//! Shaping takes the ligatures (`liga`) and the kerning (`kern`) that a font has for Latin or by
//! default, and nothing else: letters are not joined, reordered or replaced by their context, and
//! marks are not moved to their letters. So Arabic, the scripts of India and others like them come
//! out as separate letters.
//!
//! Start with `Library`: `addBytes`, `select`, then `shaper` for placed glyphs and `mask` for their
//! coverage. `InstalledFonts` is a library of the fonts of this machine.
//!
//! Which text module to use:
//! - `font_stack`: text at the size and the look of a browser, for scripts whose letters stand one
//!   after another, such as Latin, Greek, Cyrillic, Hebrew and Chinese. It needs an allocator and
//!   gives masks of bytes; the caller blends them.
//! - `burin.ttf`: the letters of a user interface without allocations: ASCII and some punctuation of
//!   one face, unhinted, also as curves for the GPU.
//! - `burin.vector_font`: a few symbols from outlines written in code.
//! - `burin.atlas`: the glyph texture that Burin's own renderers draw text from. It takes its glyphs
//!   from `ttf` and `vector_font`, not from here; `GlyphAtlas.uploadGlyphR8` accepts other bitmaps.
//!
//! Files:
//! - library: chooses and loads fonts; the entry point for text. describe: what a font file calls
//!   itself. host: the fonts installed on this machine.
//! - shaper: text to placed glyphs, for measuring and painting. shape: ligatures and kerning tables.
//! - bidi, bidi_tables: which parts of a text run from right to left.
//! - ttf: TrueType tables and outlines.
//! - glyph: one glyph to a coverage mask. cache: masks drawn before. contrast: coverage by text colour.
//! - hint_*: the automatic hinter. bytecode*: the interpreter of a font's own instructions.
//! - aa_*: exact coverage of lines and curves. synthetic: a small font for tests.
//!
//! Files derived from Skia, skrifa and the Unicode Character Database say so; the licences are in
//! LICENSE.skia, LICENSE.skrifa and LICENSE.unicode.

pub const library = @import("library.zig");
pub const describe = @import("describe.zig");
pub const shaper = @import("shaper.zig");
pub const bidi = @import("bidi.zig");
pub const ttf = @import("ttf.zig");
pub const glyph = @import("glyph.zig");
pub const cache = @import("cache.zig");
pub const contrast = @import("contrast.zig");
pub const synthetic = @import("synthetic.zig");
pub const aa_edge = @import("aa_edge.zig");
pub const aa_convex = @import("aa_convex.zig");
pub const aa_path = @import("aa_path.zig");

pub const Library = library.Library;
/// Only where there is a file system. This is the only use of host.zig.
pub const InstalledFonts = if (@import("builtin").os.tag == .freestanding) opaque {} else @import("host.zig").InstalledFonts;
pub const Glyph = shaper.Glyph;
pub const Mask = glyph.Mask;

test {
    _ = @import("tests.zig");
}
