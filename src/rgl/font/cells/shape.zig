//! What the characters are made of: filled boxes of whole pixels, and shapes
//! told by which points are inside, antialiased by samples.

const Coverage = @import("../../image.zig").Image(u8);

/// Samples across and down each pixel of a shape.
const samples = 8;

/// Fills the pixels from (x0, y0) up to (x1, y1), as far as `cell` has them.
pub fn fill(cell: Coverage, x0: i64, y0: i64, x1: i64, y1: i64, value: u8) void {
    const left: usize = @intCast(@max(0, x0));
    const right: usize = @intCast(@max(0, @min(cell.width, x1)));
    if (left >= right) return;
    var y = @max(0, y0);
    while (y < @min(cell.height, y1)) : (y += 1) @memset(cell.row(@intCast(y))[left..right], value);
}

/// Adds the points of `cell` that `shape.inside(x, y)` takes, in pixels
/// from its top left.
pub fn add(cell: Coverage, shape: anytype) void {
    for (0..cell.height) |y| {
        for (cell.row(@intCast(y)), 0..) |*pixel, x| {
            var hits: u32 = 0;
            for (0..samples) |j| for (0..samples) |i| {
                if (shape.inside(at(x, i), at(y, j))) hits += 1;
            };
            pixel.* = @max(pixel.*, @as(u8, @intCast(hits * 255 / (samples * samples))));
        }
    }
}

fn at(pixel: usize, sample: usize) f32 {
    return @as(f32, @floatFromInt(pixel)) + (@as(f32, @floatFromInt(sample)) + 0.5) / samples;
}

/// A stroke between two points, `half` as thick to each side.
pub const Stroke = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    half: f32,

    pub fn inside(self: Stroke, x: f32, y: f32) bool {
        const dx = self.x1 - self.x0;
        const dy = self.y1 - self.y0;
        const along = ((x - self.x0) * dx + (y - self.y0) * dy) / (dx * dx + dy * dy);
        const t = @min(1, @max(0, along));
        const ex = x - self.x0 - t * dx;
        const ey = y - self.y0 - t * dy;
        return ex * ex + ey * ey <= self.half * self.half;
    }
};
