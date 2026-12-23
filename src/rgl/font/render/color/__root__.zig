//! Glyphs drawn in colors: `COLR`'s paints as pixels.
//!
//! The paints are blended in sRGB-encoded values, as browsers blend them
//! (W3C Compositing and Blending Level 1) and emoji are drawn for; a
//! gradient's colors are interpolated in linear light, as CPAL asks.

const glyph = @import("glyph.zig");
const Painter = @import("Painter.zig");

pub const glyphBitmap = glyph.glyphBitmap;
pub const has = glyph.has;
pub const Error = Painter.Error;
pub const composite = @import("composite.zig");
pub const Gradient = @import("Gradient.zig");

test {
    _ = @import("_test/color.zig");
    _ = @import("_test/composite.zig");
    _ = @import("_test/gradient.zig");
}
