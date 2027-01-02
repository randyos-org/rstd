//! The box a glyph of `COLR` is drawn in: its clip box where the font gives
//! one, else the box around the outlines its paints fill.

const std = @import("std");
const rstd = @import("rstd");
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;
const aux_types = rstd.rgl.font.sfnt.aux_types;
const ColrTable = @import("../../sfnt/tables/colr/ColrTable.zig");
const Affine = @import("../../outline/transform.zig").Affine;

const V2 = @Vector(2, f64);

const Box = struct {
    lo: V2 = @splat(std.math.inf(f64)),
    hi: V2 = @splat(-std.math.inf(f64)),

    fn add(self: *Box, m: Affine, x0: f64, y0: f64, x1: f64, y1: f64) void {
        for ([_]V2{ .{ x0, y0 }, .{ x1, y0 }, .{ x0, y1 }, .{ x1, y1 } }) |p| {
            const q = m.apply(p);
            self.lo = @min(self.lo, q);
            self.hi = @max(self.hi, q);
        }
    }
};

/// The widest and highest drawn, in pixels.
const max_side = 4096;

/// In whole pixels, `m` taking font units, y up, to pixels, y down; null
/// when nothing is drawn.
pub fn of(sfnt: *const Sfnt, colr: ColrTable, glyph: GlyphIndex, root: ColrTable.Root, m: Affine) ColrTable.Error!?aux_types.GlyphBitmap {
    var box: Box = .{};
    if (try colr.clipBox(glyph)) |c| {
        box.add(m, c.x_min, c.y_min, c.x_max, c.y_max);
    } else {
        var left: u32 = 1 << 14;
        try addRoot(sfnt, colr, root, m, &box, 0, &left);
    }
    const lo = @floor(box.lo);
    const size = @ceil(box.hi) - lo;
    if (!(size[0] > 0 and size[1] > 0)) return null;
    if (size[0] > max_side or size[1] > max_side) return error.PaintInvalid;
    if (@reduce(.Max, @abs(lo)) > std.math.maxInt(i16)) return error.PaintInvalid;
    return .{ .width = @intFromFloat(size[0]), .height = @intFromFloat(size[1]), .off_x = @intFromFloat(lo[0]), .off_y = @intFromFloat(lo[1]) };
}

fn addRoot(sfnt: *const Sfnt, colr: ColrTable, root: ColrTable.Root, m: Affine, box: *Box, depth: u32, left: *u32) ColrTable.Error!void {
    switch (root) {
        .paint => |p| try addPaint(sfnt, colr, p, m, box, depth, left),
        .layers => |l| for (0..l.count) |i| {
            addGlyph(sfnt, (try colr.layer(@as(usize, l.first) + i)).glyph, m, box);
        },
    }
}

fn addPaint(sfnt: *const Sfnt, colr: ColrTable, offset: usize, m: Affine, box: *Box, depth: u32, left: *u32) ColrTable.Error!void {
    if (depth > 64 or left.* == 0) return error.PaintInvalid;
    left.* -= 1;
    switch (try colr.paintAt(offset)) {
        .layers => |l| for (0..l.count) |i| {
            try addPaint(sfnt, colr, try colr.layerPaint(@as(usize, l.first) + i), m, box, depth + 1, left);
        },
        // nothing is drawn outside its outline
        .glyph => |g| addGlyph(sfnt, g.glyph, m, box),
        .colr_glyph => |g| if (try colr.root(g)) |root| try addRoot(sfnt, colr, root, m, box, depth + 1, left),
        .transform => |t| try addPaint(sfnt, colr, t.paint, m.after(t.m), box, depth + 1, left),
        .composite => |c| {
            try addPaint(sfnt, colr, c.source, m, box, depth + 1, left);
            try addPaint(sfnt, colr, c.backdrop, m, box, depth + 1, left);
        },
        // these fill what is around them, not a box of their own
        .solid, .linear, .radial, .sweep => {},
    }
}

fn addGlyph(sfnt: *const Sfnt, glyph: GlyphIndex, m: Affine, box: *Box) void {
    const b = sfnt.getGlyphBoundingBox(glyph) orelse return;
    if (b.x_max <= b.x_min or b.y_max <= b.y_min) return;
    box.add(m, @floatFromInt(b.x_min), @floatFromInt(b.y_min), @floatFromInt(b.x_max), @floatFromInt(b.y_max));
}
