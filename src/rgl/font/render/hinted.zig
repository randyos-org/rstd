//! Hinted glyph bitmaps: a hinted outline (`hint.Font`, 26.6 pixels) drawn
//! by the coverage rasterizer, in a box sized as FreeType 2.14.3 sizes it
//! for a gray target (`src/base/ftobjs.c` `ft_glyphslot_preset_bitmap`:
//! the control box's floor and ceiling), the outline walked as
//! `FT_Outline_Decompose` (`src/base/ftoutln.c`) walks it.

const std = @import("std");
const rstd = @import("rstd");
const aux_types = rstd.rgl.font.sfnt.aux_types;
const hint = rstd.rgl.font.hint;
const rasterize = rstd.rgl.font.render.rasterize;

const Allocator = std.mem.Allocator;
const Vertex = aux_types.Vertex;
const Coverage = @import("../../image.zig").Image(u8);

/// `GlyphTooLarge`: a bitmap past 65535 pixels, or a vertex past `i16`.
pub const Error = error{ GlyphTooLarge, InvalidOutline } || hint.Font.Error;

pub const HintedBitmap = struct {
    bitmap: aux_types.GlyphBitmap,
    /// 26.6 pixels: whole pixels unless unhinted.
    advance: i32,
    lsb_delta: i32,
    rsb_delta: i32,
    /// 26.6 pixels per em the glyph is at (`hint.Glyph.em`).
    em: u32 = 0,

    /// The advance in pixels at `size`, 26.6 pixels per em: the hinter's,
    /// scaled from `em` where TrueType hinting took the whole ppem, as
    /// DirectWrite's GDI-compatible glyph metrics are.
    pub fn advanceAt(r: HintedBitmap, size: u32) f32 {
        const px = @as(f32, @floatFromInt(r.advance)) / 64;
        if (r.em == 0 or r.em == size) return px;
        return px * @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(r.em));
    }
};

const tag_on = 1;
const tag_cubic = 2;

/// `p`, `c0` and `c1` shifted right by `shift` bits, as `i16`.
fn vertex(kind: Vertex.Type, p: [2]i32, c0: [2]i32, c1: [2]i32, shift: u5) Error!Vertex {
    const fits = struct {
        fn f(v: i32, s: u5) Error!i16 {
            return std.math.cast(i16, v >> s) orelse error.GlyphTooLarge;
        }
    }.f;
    return .{ .type = kind, .x = try fits(p[0], shift), .y = try fits(p[1], shift), .cx = try fits(c0[0], shift), .cy = try fits(c0[1], shift), .cx1 = try fits(c1[0], shift), .cy1 = try fits(c1[1], shift) };
}

fn mid(a: [2]i32, b: [2]i32) [2]i32 {
    return .{ @divFloor(a[0] + b[0], 2), @divFloor(a[1] + b[1], 2) };
}

/// The outline as moves, lines, conics and cubics, in 26.6 units; the
/// caller owns it. `FT_Outline_Decompose`: a contour starting off the
/// curve starts at its last point, or between its first and last.
pub fn toVertices(allocator: Allocator, g: hint.Glyph) Error![]Vertex {
    return toVerticesShifted(allocator, g, 0);
}

/// As `toVertices`, in units of `1 << shift` 26.6 units.
fn toVerticesShifted(allocator: Allocator, g: hint.Glyph, shift: u5) Error![]Vertex {
    var out: std.ArrayList(Vertex) = .empty;
    errdefer out.deinit(allocator);
    var first: usize = 0;
    for (g.contours) |end_u16| {
        const end: usize = end_u16;
        defer first = end + 1;
        if (end < first) continue;
        const pts = g.points[first .. end + 1];
        const tags = g.tags[first .. end + 1];
        var limit = pts.len;
        var at: usize = 0;
        var start = pts[0];
        if (tags[0] & 3 != tag_on) {
            // FreeType rejects a contour starting on a cubic point
            if (tags[0] & 3 == tag_cubic) continue;
            if (tags[limit - 1] & 3 == tag_on) {
                start = pts[limit - 1];
                limit -= 1;
            } else start = mid(pts[0], pts[limit - 1]);
            // the first point is a control point: keep it
            at = 0;
        } else at = 1;
        try out.append(allocator, try vertex(.vmove, start, .{ 0, 0 }, .{ 0, 0 }, shift));
        var i = at;
        while (i < limit) {
            const p = pts[i];
            switch (tags[i] & 3) {
                tag_on => {
                    try out.append(allocator, try vertex(.vline, p, .{ 0, 0 }, .{ 0, 0 }, shift));
                    i += 1;
                },
                tag_cubic => {
                    // two cubic controls, then an on point or the start
                    if (i + 1 >= limit or tags[i + 1] & 3 != tag_cubic) return error.InvalidOutline;
                    const c1 = pts[i + 1];
                    const to = if (i + 2 < limit) pts[i + 2] else start;
                    try out.append(allocator, try vertex(.vcubic, to, p, c1, shift));
                    i += 3;
                },
                else => {
                    // conics: an implied on point between two of them
                    var control = p;
                    i += 1;
                    while (true) {
                        if (i >= limit) {
                            try out.append(allocator, try vertex(.vcurve, start, control, .{ 0, 0 }, shift));
                            break;
                        }
                        const q = pts[i];
                        if (tags[i] & 3 == tag_on) {
                            try out.append(allocator, try vertex(.vcurve, q, control, .{ 0, 0 }, shift));
                            i += 1;
                            break;
                        }
                        try out.append(allocator, try vertex(.vcurve, mid(control, q), control, .{ 0, 0 }, shift));
                        control = q;
                        i += 1;
                    }
                    continue;
                },
            }
        }
        // back to the start
        try out.append(allocator, try vertex(.vline, start, .{ 0, 0 }, .{ 0, 0 }, shift));
    }
    return out.toOwnedSlice(allocator);
}

/// Glyph `gid` hinted at `ppem` per `opts`, its coverage appended to
/// `pixels` (left to right, top to bottom, 0 transparent).
pub fn glyphBitmapHinted(font: *hint.Font, gpa: Allocator, pixels: *std.ArrayList(u8), gid: u16, ppem: u16, opts: hint.Font.Options) Error!HintedBitmap {
    return glyphBitmapHintedSize(font, gpa, pixels, gid, @as(u32, ppem) << 6, opts, .{});
}

/// As `glyphBitmapHinted`, at `size`, 26.6 pixels per em (`hint.Font.loadSize`),
/// antialiased and shaded per `cov`.
pub fn glyphBitmapHintedSize(font: *hint.Font, gpa: Allocator, pixels: *std.ArrayList(u8), gid: u16, size: u32, opts: hint.Font.Options, cov: rasterize.coverage.Options) Error!HintedBitmap {
    return glyphBitmapHintedShifted(font, gpa, pixels, gid, size, 0, opts, cov);
}

/// As `glyphBitmapHintedSize`, the hinted outline moved right by `shift_x`,
/// 26.6 pixels, before it is rasterized: the glyph at a fraction of a pixel.
pub fn glyphBitmapHintedShifted(font: *hint.Font, gpa: Allocator, pixels: *std.ArrayList(u8), gid: u16, size: u32, shift_x: i32, opts: hint.Font.Options, cov: rasterize.coverage.Options) Error!HintedBitmap {
    var g = try font.loadSize(gpa, gid, size, opts);
    defer g.deinit(gpa);
    for (g.points) |*p| p[0] += shift_x;
    var r: HintedBitmap = .{ .bitmap = .empty, .advance = g.advance, .lsb_delta = g.lsb_delta, .rsb_delta = g.rsb_delta, .em = g.em };
    if (g.points.len == 0) return r;
    var lo: [2]i32 = g.points[0];
    var hi: [2]i32 = g.points[0];
    for (g.points) |p| for (0..2) |k| {
        lo[k] = @min(lo[k], p[k]);
        hi[k] = @max(hi[k], p[k]);
    };
    const x0 = lo[0] >> 6;
    const y0 = lo[1] >> 6;
    const x1 = (hi[0] + 63) >> 6;
    const y1 = (hi[1] + 63) >> 6;
    const w: u32 = @intCast(x1 - x0);
    const h: u32 = @intCast(y1 - y0);
    if (w == 0 or h == 0) return r;
    const box: aux_types.GlyphBitmap = .{
        .width = std.math.cast(u16, w) orelse return error.GlyphTooLarge,
        .height = std.math.cast(u16, h) orelse return error.GlyphTooLarge,
        .off_x = std.math.cast(i16, x0) orelse return error.GlyphTooLarge,
        .off_y = std.math.cast(i16, -y1) orelse return error.GlyphTooLarge,
    };
    // the vertices are `i16`: past 512 pixels, coarser than 1/64 pixel
    var shift: u5 = 0;
    const reach: u32 = @max(@max(@abs(lo[0]), @abs(lo[1])), @max(@abs(hi[0]), @abs(hi[1])));
    while (reach >> shift > std.math.maxInt(i16)) shift += 1;
    const vertices = try toVerticesShifted(gpa, g, shift);
    defer gpa.free(vertices);
    const bmp: Coverage = .{ .width = w, .height = h, .data = try pixels.addManyAsSlice(gpa, w * h) };
    errdefer pixels.shrinkRetainingCapacity(pixels.items.len - bmp.data.len);
    const unit = @as(f32, @floatFromInt(@as(u32, 1) << shift)) / 64.0;
    try rasterize.rasterize(gpa, bmp, vertices, .{
        .flatness_in_pixels = 0.35,
        .scale_x = unit,
        .scale_y = unit,
        .shift_x = 0,
        .shift_y = 0,
        .off_x = x0,
        .off_y = -y1,
        .invert = true,
        .coverage = cov,
    });
    r.bitmap = box;
    return r;
}
