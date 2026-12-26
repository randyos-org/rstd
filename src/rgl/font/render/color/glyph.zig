//! A glyph of `COLR` drawn into a bitmap of its own.

const std = @import("std");
const Sfnt = @import("../../sfnt/Sfnt.zig");
const GlyphIndex = @import("../../sfnt/types.zig").GlyphIndex;
const aux_types = @import("../../sfnt/aux_types.zig");
const ColrTable = @import("../../sfnt/tables/colr/ColrTable.zig");
const Affine = @import("../../outline/transform.zig").Affine;
const RGBA = @import("../../../color/__root__.zig").RGBA;
const Painter = @import("Painter.zig");
const V4 = @import("composite.zig").V4;
const bounds = @import("bounds.zig");

const Allocator = std.mem.Allocator;

/// Whether the font draws `glyph` in colors.
pub fn has(sfnt: *const Sfnt, glyph: GlyphIndex) bool {
    const colr = sfnt.colr orelse return false;
    if (sfnt.cpal == null) return false;
    return (colr.root(glyph) catch null) != null;
}

/// `glyph` at `scale` pixels per font unit, its pixels appended to `pixels`
/// left to right and top to bottom, sRGB-encoded with straight alpha;
/// `foreground` is drawn for the palette's "text color". Null when the font
/// does not draw it in colors.
pub fn glyphBitmap(gpa: Allocator, sfnt: *const Sfnt, pixels: *std.ArrayList(RGBA), glyph: GlyphIndex, scale: f32, foreground: RGBA) Painter.Error!?aux_types.GlyphBitmap {
    const colr = sfnt.colr orelse return null;
    const cpal = sfnt.cpal orelse return null;
    const root = try colr.root(glyph) orelse return null;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const m: Affine = .scale(scale, -@as(f64, scale));
    const box = try bounds.of(sfnt, colr, glyph, root, m) orelse return .empty;
    if (box.width == 0 or box.height == 0) return .empty;
    var painter: Painter = .{
        .arena = arena_state.allocator(),
        .sfnt = sfnt,
        .colr = colr,
        .cpal = cpal,
        .foreground = foreground,
        .width = box.width,
        .height = box.height,
        .x0 = box.off_x,
        .y0 = box.off_y,
    };
    const canvas = try painter.canvas();
    try painter.drawRoot(root, m, canvas);
    const out = try pixels.addManyAsSlice(gpa, canvas.len);
    for (out, canvas) |*o, c| o.* = straight(c);
    return box;
}

fn straight(c: V4) RGBA {
    const a = std.math.clamp(c[3], 0, 1);
    // white where nothing is, as the pages of the glyph cache are
    if (a < 0.5 / 255.0) return .{ .r = 255, .g = 255, .b = 255, .a = 0 };
    var out: [3]u8 = undefined;
    inline for (&out, 0..) |*o, i| o.* = @intFromFloat(@round(std.math.clamp(c[i] / a, 0, 1) * 255));
    return .{ .r = out[0], .g = out[1], .b = out[2], .a = @intFromFloat(@round(a * 255)) };
}
