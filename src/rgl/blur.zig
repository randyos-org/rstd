//! A Gaussian blur of part of an image, for the software surface: the
//! blur pass of `r_window_submit` (`src/render/d3d11/render_d3d11.c`, with
//! its shader in `render_d3d11.mdesk`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. Its weights,
//! a horizontal then a vertical pass in linear light, the edges clamped,
//! and the mask of the rounded corners; the vertical pass reads the
//! horizontal one's results above and below the area too, where the
//! reference reads what its scratch texture held before.

const std = @import("std");
const color = @import("color/__root__.zig");
const rect = @import("rect.zig");
const RgbaImage = @import("image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const Bounds = rect.Bounds;
const srgb8 = color.srgb8;
/// A pixel in linear light; the fourth lane is not used.
const Px = @Vector(4, f32);

/// The most taps on each side, as the reference's kernel holds.
pub const max_taps = 64;

/// The kernel's weights from `blur_size`, the center's first; the count
/// of taps on each side, center included. One tap is no blur.
pub fn weights(blur_size: f32, out: *[max_taps]f32) usize {
    @memset(out, 0);
    const size = @min(blur_size, max_taps);
    const count: usize = if (size > 0) @intFromFloat(@round(size)) else 0;
    const stdev = (size - 1) / 2;
    out[0] = 1;
    if (stdev > 0) {
        const scale = 1 / @sqrt(2 * std.math.pi * stdev * stdev);
        for (0..count) |i| {
            const x: f32 = @floatFromInt(i);
            out[i] = scale * @exp(-x * x / (2 * stdev * stdev));
        }
    }
    if (out[0] > 1 or count <= 1) {
        @memset(out, 0);
        out[0] = 1;
        return 1;
    }
    return count;
}

/// Blurs what `img` holds under `area`, within `clip` (none when null)
/// and inside the corners of radii `corner_radii` (by `rect.Corner`); the
/// pixels it writes are opaque. Its scratch comes from `gpa`.
pub fn blurPixels(gpa: Allocator, img: *RgbaImage, area: Bounds, clip: ?Bounds, blur_size: f32, corner_radii: [4]f32) Allocator.Error!void {
    var w: [max_taps]f32 = undefined;
    const count = weights(blur_size, &w);
    if (count <= 1) return;
    const reach = count - 1;
    // the pixels whose centers are in the area and the clip, as a scissor
    // of whole pixels takes them
    var lo_x = @ceil(area.min.x - 0.5);
    var lo_y = @ceil(area.min.y - 0.5);
    var hi_x = @ceil(area.max.x - 0.5);
    var hi_y = @ceil(area.max.y - 0.5);
    if (clip) |c| {
        lo_x = @max(lo_x, @trunc(c.min.x));
        lo_y = @max(lo_y, @trunc(c.min.y));
        hi_x = @min(hi_x, @trunc(c.max.x));
        hi_y = @min(hi_y, @trunc(c.max.y));
    }
    const width: f32 = @floatFromInt(img.width);
    const height: f32 = @floatFromInt(img.height);
    const x0: usize = @intFromFloat(std.math.clamp(lo_x, 0, width));
    const y0: usize = @intFromFloat(std.math.clamp(lo_y, 0, height));
    const x1: usize = @intFromFloat(std.math.clamp(hi_x, 0, width));
    const y1: usize = @intFromFloat(std.math.clamp(hi_y, 0, height));
    if (x0 >= x1 or y0 >= y1) return;

    // the horizontal pass, over the rows the vertical one reads
    const ry0 = y0 -| reach;
    const ry1 = @min(img.height, y1 + reach);
    const cols = x1 - x0;
    const across = try gpa.alloc(Px, cols * (ry1 - ry0));
    defer gpa.free(across);
    const row = try gpa.alloc(Px, img.width);
    defer gpa.free(row);
    for (ry0..ry1) |y| {
        const line = img.data[y * img.width ..][0..img.width];
        // only the columns the taps reach are decoded
        const lx = x0 -| reach;
        const hx = @min(img.width, x1 + reach);
        for (line[lx..hx], row[lx..hx]) |p, *d| d.* = .{ srgb8.decode(p.r), srgb8.decode(p.g), srgb8.decode(p.b), 0 };
        const out = across[(y - ry0) * cols ..][0..cols];
        for (out, x0..) |*o, x| o.* = sum(row, x, &w, count);
    }

    // the vertical pass, masked by the corners
    const cx = (area.min.x + area.max.x) / 2;
    const cy = (area.min.y + area.max.y) / 2;
    const half_x = (area.max.x - area.min.x) / 2 - 2;
    const half_y = (area.max.y - area.min.y) / 2 - 2;
    const column = try gpa.alloc(Px, ry1 - ry0);
    defer gpa.free(column);
    for (x0..x1) |x| {
        for (column, 0..) |*d, i| d.* = across[i * cols + (x - x0)];
        const px = @as(f32, @floatFromInt(x)) + 0.5 - cx;
        for (y0..y1) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            if (!inside(px, py, half_x, half_y, corner_radii)) continue;
            const c = sum(column, y - ry0, &w, count);
            img.data[y * img.width + x] = .{ .r = srgb8.encode(c[0]), .g = srgb8.encode(c[1]), .b = srgb8.encode(c[2]), .a = 255 };
        }
    }
}

/// The weighted sum of the taps around `at` in `line`, its ends clamped.
fn sum(line: []const Px, at: usize, w: *const [max_taps]f32, count: usize) Px {
    var c = line[at] * @as(Px, @splat(w[0]));
    const reach = count - 1;
    if (at >= reach and at + reach < line.len) {
        for (1..count) |i| c += (line[at - i] + line[at + i]) * @as(Px, @splat(w[i]));
    } else for (1..count) |i| {
        c += (line[at -| i] + line[@min(line.len - 1, at + i)]) * @as(Px, @splat(w[i]));
    }
    return c;
}

/// Whether a pixel at `(px, py)` from the area's center is kept by the
/// reference's mask: its rounded rectangle, 2 pixels in, where the
/// coverage is at least 0.9.
fn inside(px: f32, py: f32, half_x: f32, half_y: f32, radii: [4]f32) bool {
    const corner: rect.Corner = if (px < 0) (if (py < 0) .top_left else .bottom_left) else if (py < 0) .top_right else .bottom_right;
    const r = radii[@backingInt(corner)];
    const qx = @max(@abs(px) - half_x + r, 0);
    const qy = @max(@abs(py) - half_y + r, 0);
    const sdf = @sqrt(qx * qx + qy * qy) - r;
    const t = std.math.clamp(sdf / 2, 0, 1);
    return 1 - t * t * (3 - 2 * t) >= 0.9;
}

test {
    _ = @import("_test/blur.zig");
}
