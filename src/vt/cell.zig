//! A cell of a terminal's grid and the look of its character.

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

pub const Cell = struct {
    char: u21 = ' ',
    style: Style = .{},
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
