//! What of text shaping rgl does: a sequence of characters that makes one
//! emoji, drawn as the one glyph a font's ligatures give it; and, where
//! asked, a line's contextual alternates (`calt`), one glyph a character
//! (`font.cache.Alternates`, `sfnt.tables.GsubTable.Plan`). Text of the
//! scripts that need more (Arabic's joined letters, the Indic scripts'
//! clusters, right-to-left order, marks placed on letters) is not shaped:
//! each character is drawn by its own glyph, in order.

pub const emoji = @import("emoji.zig");
pub const utf8 = @import("utf8.zig");

test {
    _ = emoji;
}
