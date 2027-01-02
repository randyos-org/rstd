//! A glyph's outline under any affine transform as coverage, in the box
//! around it.

const std = @import("std");
const rstd = @import("rstd");
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;
const Affine = @import("../../outline/transform.zig").Affine;
const rasterize = rstd.rgl.font.render.rasterize;
const flattenCurves = rstd.rgl.font.render.tessellate.flattenCurves;

const Allocator = std.mem.Allocator;

const Mask = @This();

/// The top left pixel, with y down.
x0: i32,
y0: i32,
width: u32,
height: u32,
/// 0 outside, 255 inside.
data: []const u8,

pub const Error = Allocator.Error || error{OutlineInvalid};

/// The widest and highest drawn, in pixels.
const max_side = 4096;

/// `glyph` with `m` taking font units, y up, to pixels, y down; allocated
/// from `arena`. Null when it covers nothing.
pub fn of(arena: Allocator, sfnt: Sfnt, glyph: GlyphIndex, m: Affine) Error!?Mask {
    const vertices = sfnt.glyphShape(arena, glyph) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.OutlineInvalid,
    };
    if (vertices.len == 0) return null;
    // how much a font unit grows at most
    const grow = @max(std.math.hypot(m.a, m.b), std.math.hypot(m.c, m.d));
    if (!(grow > 0) or !std.math.isFinite(grow)) return null;
    const curves = try flattenCurves(arena, vertices, @floatCast(0.35 / grow));
    var lo: @Vector(2, f64) = @splat(std.math.inf(f64));
    var hi: @Vector(2, f64) = @splat(-std.math.inf(f64));
    for (curves.points) |*p| {
        const q = m.apply(.{ p.x, p.y });
        p.* = .{ .x = @floatCast(q[0]), .y = @floatCast(q[1]) };
        lo = @min(lo, q);
        hi = @max(hi, q);
    }
    lo = @floor(lo);
    hi = @ceil(hi);
    const size = hi - lo;
    if (!(size[0] > 0 and size[1] > 0)) return null;
    if (size[0] > max_side or size[1] > max_side) return error.OutlineInvalid;
    if (@reduce(.Max, @abs(lo)) > 1 << 20) return error.OutlineInvalid;
    const w: u32 = @intFromFloat(size[0]);
    const h: u32 = @intFromFloat(size[1]);
    const data = try arena.alloc(u8, @as(usize, w) * h);
    const x0: i32 = @intFromFloat(lo[0]);
    const y0: i32 = @intFromFloat(lo[1]);
    try rasterize.rasterizeCurves(arena, .{ .width = w, .height = h, .data = data }, curves, x0, y0);
    return .{ .x0 = x0, .y0 = y0, .width = w, .height = h, .data = data };
}
