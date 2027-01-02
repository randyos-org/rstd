pub const sfnt = @import("sfnt/__root__.zig");
pub const msdf = @import("msdf/__root__.zig");
pub const render = @import("render/__root__.zig");
pub const cache = @import("cache/__root__.zig");
/// Line drawing characters that fill the cells of a grid of text (rstd N483).
pub const cells = @import("cells/__root__.zig");
/// Characters that are drawn as one glyph.
pub const shape = @import("shape/__root__.zig");
pub const vga = @import("vga/__root__.zig");
pub const hint = @import("hint/__root__.zig");
/// Glyph outlines in floating point, made into TrueType contours (rstd N322).
pub const outline = @import("outline/__root__.zig");
/// Icon fonts made from a list of glyphs of other fonts and SVG files (rstd N324).
pub const iconfont = @import("iconfont/__root__.zig");
const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    zigstd.testRefAllDecls(@This());
}
