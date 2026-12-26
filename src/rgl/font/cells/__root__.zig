//! Characters drawn to fill the cell of a grid of text, whatever its size
//! and whatever the font has: box drawing (U+2500 to U+257F), block elements
//! (U+2580 to U+259F) and the powerline separators (U+E0B0 to U+E0BF), so
//! that lines, blocks and separators meet those of the cells beside them.
//! `font.cache`'s `cellGlyph` keeps them and `drawlist`'s `cellGlyph` draws them.

const std = @import("std");
const blocks = @import("blocks.zig");
const lines = @import("lines.zig");
const powerline = @import("powerline.zig");
const Coverage = @import("../../image.zig").Image(u8);

/// Whether `codepoint` is drawn here.
pub fn has(codepoint: u21) bool {
    return switch (codepoint) {
        0x2500...0x259F, 0xE0B0...0xE0BF => true,
        else => false,
    };
}

/// Draws `codepoint` over the whole of `cell`, whose pixels are 0 before;
/// nothing for a character `has` is false for.
pub fn draw(cell: Coverage, codepoint: u21) void {
    if (cell.width == 0 or cell.height == 0) return;
    switch (codepoint) {
        0x2500...0x257F => lines.draw(cell, codepoint),
        0x2580...0x259F => blocks.draw(cell, codepoint),
        0xE0B0...0xE0BF => powerline.draw(cell, codepoint),
        else => {},
    }
}

/// The thickness of a light line in a cell `width` pixels wide.
pub fn lineWidth(width: u32) u32 {
    return @max(1, (width + 4) / 8);
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("_test/cells.zig");
}
