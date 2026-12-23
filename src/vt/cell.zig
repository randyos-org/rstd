//! A cell of a terminal's grid and the look of its character.

const std = @import("std");

pub const Color = union(enum) {
    default,
    /// 0 to 15 the terminal's own colors, 16 to 255 xterm's palette.
    index: u8,
    rgb: [3]u8,
};

pub const Style = struct {
    fg: Color = .default,
    bg: Color = .default,
    bold: bool = false,
    faint: bool = false,
    italic: bool = false,
    underline: bool = false,
    blink: bool = false,
    inverse: bool = false,
    hidden: bool = false,
    strike: bool = false,
};

/// As many as Unicode's longest emoji has after its first (a couple's kiss
/// with both skin tones).
pub const max_marks = 9;

/// Which part of a character a cell holds.
pub const Part = enum(u8) {
    /// A character of one cell.
    whole,
    /// The first of a wide character's two cells, which holds it.
    left,
    /// The second, which holds nothing.
    right,
    /// A blank at the end of a line where a wide character did not fit,
    /// which copies as nothing.
    pad,
};

pub const Cell = struct {
    char: u21 = ' ',
    /// The code points joined to `char` into one character (combining
    /// marks, a variation selector, the rest of an emoji sequence), 0 after
    /// the last; those past `max_marks` are dropped.
    marks: [max_marks]u21 = @splat(0),
    style: Style = .{},
    part: Part = .whole,
    /// Part of a link the program wrote (`OSC 8`; `Screen.hyperlink`).
    link: bool = false,

    /// The marks joined to `char`.
    pub fn joined(self: *const Cell) []const u21 {
        const n = std.mem.findScalar(u21, &self.marks, 0) orelse max_marks;
        return self.marks[0..n];
    }
};

/// xterm's default colors 0 to 15.
pub const basic = [16][3]u8{
    .{ 0, 0, 0 },       .{ 205, 0, 0 },   .{ 0, 205, 0 },   .{ 205, 205, 0 },
    .{ 0, 0, 238 },     .{ 205, 0, 205 }, .{ 0, 205, 205 }, .{ 229, 229, 229 },
    .{ 127, 127, 127 }, .{ 255, 0, 0 },   .{ 0, 255, 0 },   .{ 255, 255, 0 },
    .{ 92, 92, 255 },   .{ 255, 0, 255 }, .{ 0, 255, 255 }, .{ 255, 255, 255 },
};

/// xterm's palette entry `i` as red, green and blue.
pub fn paletteRgb(i: u8) [3]u8 {
    if (i < 16) return basic[i];
    if (i >= 232) {
        const v: u8 = 8 + (i - 232) * 10;
        return .{ v, v, v };
    }
    const n = i -% 16;
    const steps = [6]u8{ 0, 95, 135, 175, 215, 255 };
    return .{ steps[n / 36], steps[(n / 6) % 6], steps[n % 6] };
}
