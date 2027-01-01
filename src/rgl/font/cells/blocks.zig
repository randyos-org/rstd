//! Block elements, U+2580 to U+259F. The eighths of a cell are rounded to
//! whole pixels from its bottom and its left, the same for every character,
//! so that two that share an edge leave no gap and do not overlap.

const Coverage = @import("../../image.zig").Image(u8);
const fill = @import("shape.zig").fill;

pub fn draw(cell: Coverage, codepoint: u21) void {
    const w: i64 = cell.width;
    const h: i64 = cell.height;
    const mid_x = eighths(w, 4);
    const mid_y = h - eighths(h, 4);
    switch (codepoint) {
        0x2580 => fill(cell, 0, 0, w, mid_y, 255),
        0x2581...0x2588 => fill(cell, 0, h - eighths(h, codepoint - 0x2580), w, h, 255),
        0x2589...0x258F => fill(cell, 0, 0, eighths(w, 0x2590 - codepoint), h, 255),
        0x2590 => fill(cell, mid_x, 0, w, h, 255),
        // light, medium and dark shade
        0x2591 => fill(cell, 0, 0, w, h, 64),
        0x2592 => fill(cell, 0, 0, w, h, 128),
        0x2593 => fill(cell, 0, 0, w, h, 192),
        0x2594 => fill(cell, 0, 0, w, eighths(h, 1), 255),
        0x2595 => fill(cell, w - eighths(w, 1), 0, w, h, 255),
        0x2596...0x259F => {
            const q = quadrants[codepoint - 0x2596];
            if (q & upper_left != 0) fill(cell, 0, 0, mid_x, mid_y, 255);
            if (q & upper_right != 0) fill(cell, mid_x, 0, w, mid_y, 255);
            if (q & lower_left != 0) fill(cell, 0, mid_y, mid_x, h, 255);
            if (q & lower_right != 0) fill(cell, mid_x, mid_y, w, h, 255);
        },
        else => {},
    }
}

const upper_left = 1;
const upper_right = 2;
const lower_left = 4;
const lower_right = 8;

/// U+2596 to U+259F.
const quadrants = [10]u8{
    lower_left,
    lower_right,
    upper_left,
    upper_left | lower_left | lower_right,
    upper_left | lower_right,
    upper_left | upper_right | lower_left,
    upper_left | upper_right | lower_right,
    upper_right,
    upper_right | lower_left,
    upper_right | lower_left | lower_right,
};

/// `n` eighths of `length`, at least a pixel.
fn eighths(length: i64, n: i64) i64 {
    return @max(1, @divFloor(length * n + 4, 8));
}
