//! Combining marks over the character before them. rgl does not apply a
//! font's mark positioning (`GPOS`), so a mark of no width (general
//! category Mn or Me, as libghostty-vt measures it) advances nothing and is
//! drawn over its character: a mark the font gives an advance of its own
//! (a monospaced font's, drawn inside a cell) with that advance centered on
//! the character's, one with none with its pixels centered on it, since
//! fonts draw those either side of the pen.

const ghostty = @import("../../../vt/ghostty.zig");
const rstd = @import("rstd");
const width = rstd.vt.width;

/// Whether `cp` is a combining mark drawn over the character before it;
/// none in a build without libghostty-vt (`-Dvt`).
pub fn isMark(cp: u21) bool {
    // the first combining marks are U+0300
    if (!ghostty.available or cp < 0x300) return false;
    const p = width.props(cp);
    return p.width == 0 and !p.ignorable;
}

/// Where the pen goes for a mark's glyph, `advance` wide, its pixels from
/// `ink_x` past the pen and `ink_w` wide, to sit over a character drawn
/// from `base_x`, `base_w` wide.
pub fn penOver(advance: f32, ink_x: f32, ink_w: f32, base_x: f32, base_w: f32) f32 {
    if (advance > 0) return base_x + (base_w - advance) / 2;
    return base_x + (base_w - ink_w) / 2 - ink_x;
}
