//! The powerline separators, U+E0B0 to U+E0BF: triangles and half ellipses
//! from one side of the cell to the other, and their outlines.

const Coverage = @import("../../image.zig").Image(u8);
const rstd = @import("rstd");
const cells = rstd.rgl.font.cells;
const shape = @import("shape.zig");

pub fn draw(cell: Coverage, codepoint: u21) void {
    const w: f32 = @floatFromInt(cell.width);
    const h: f32 = @floatFromInt(cell.height);
    const line: f32 = @floatFromInt(cells.lineWidth(cell.width));
    const falling: shape.Stroke = .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h, .half = line / 2 };
    const rising: shape.Stroke = .{ .x0 = 0, .y0 = h, .x1 = w, .y1 = 0, .half = line / 2 };
    switch (codepoint) {
        0xE0B0, 0xE0B2 => shape.add(cell, Arrow{ .w = w, .h = h, .left = codepoint == 0xE0B2 }),
        0xE0B1, 0xE0B3 => {
            const from: f32 = if (codepoint == 0xE0B1) 0 else w;
            const tip = if (codepoint == 0xE0B1) w - line / 2 else line / 2;
            shape.add(cell, shape.Stroke{ .x0 = from, .y0 = 0, .x1 = tip, .y1 = h / 2, .half = line / 2 });
            shape.add(cell, shape.Stroke{ .x0 = from, .y0 = h, .x1 = tip, .y1 = h / 2, .half = line / 2 });
        },
        0xE0B4...0xE0B7 => shape.add(cell, HalfEllipse{ .w = w, .h = h, .left = codepoint >= 0xE0B6, .line = if (codepoint & 1 == 1) line else 0 }),
        0xE0B8 => shape.add(cell, Corner{ .w = w, .h = h, .right = false, .top = false }),
        0xE0BA => shape.add(cell, Corner{ .w = w, .h = h, .right = true, .top = false }),
        0xE0BC => shape.add(cell, Corner{ .w = w, .h = h, .right = false, .top = true }),
        0xE0BE => shape.add(cell, Corner{ .w = w, .h = h, .right = true, .top = true }),
        0xE0B9, 0xE0BF => shape.add(cell, falling),
        0xE0BB, 0xE0BD => shape.add(cell, rising),
        else => {},
    }
}

/// A triangle on the whole of one side, its tip at the middle of the other.
const Arrow = struct {
    w: f32,
    h: f32,
    /// Its tip is on the left.
    left: bool,

    pub fn inside(self: Arrow, x: f32, y: f32) bool {
        const from = if (self.left) self.w - x else x;
        return from / self.w <= 1 - @abs(2 * y / self.h - 1);
    }
};

/// Half an ellipse on the whole of one side, up to the other.
const HalfEllipse = struct {
    w: f32,
    h: f32,
    /// It bulges to the left.
    left: bool,
    /// Its outline's thickness; 0 fills it.
    line: f32,

    pub fn inside(self: HalfEllipse, x: f32, y: f32) bool {
        const from = if (self.left) self.w - x else x;
        const across = y - self.h / 2;
        if (!within(from, across, self.w, self.h / 2)) return false;
        return self.line == 0 or !within(from, across, self.w - self.line, self.h / 2 - self.line);
    }

    fn within(x: f32, y: f32, a: f32, b: f32) bool {
        if (a <= 0 or b <= 0) return false;
        return (x / a) * (x / a) + (y / b) * (y / b) <= 1;
    }
};

/// Half the cell, on one side of a diagonal.
const Corner = struct {
    w: f32,
    h: f32,
    right: bool,
    top: bool,

    pub fn inside(self: Corner, x: f32, y: f32) bool {
        const across = if (self.right) 1 - x / self.w else x / self.w;
        const down = if (self.top) y / self.h else 1 - y / self.h;
        return across + down <= 1;
    }
};
