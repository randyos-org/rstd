//! The paints of `COLR` version 1 as plain data, one read at a time; a
//! paint names those below it by their offset in the table. The variable
//! forms are read as their static ones, at the default instance.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.rgl.font.sfnt.types;
const Reader = @import("../Reader.zig");
const Affine = @import("../../../outline/transform.zig").Affine;

const GlyphIndex = types.GlyphIndex;
const V2 = @Vector(2, f64);

pub const Error = Reader.Error || error{PaintInvalid};

pub const Paint = union(enum) {
    /// Paints of the layer list, the lowest first.
    layers: struct { first: u32, count: u8 },
    solid: Color,
    linear: struct { line: ColorLine, p0: V2, p1: V2, p2: V2 },
    radial: struct { line: ColorLine, c0: V2, r0: f64, c1: V2, r1: f64 },
    /// In degrees, counterclockwise from the x axis.
    sweep: struct { line: ColorLine, center: V2, start: f64, end: f64 },
    /// `paint` within the outline of `glyph`.
    glyph: struct { paint: usize, glyph: GlyphIndex },
    /// What the table draws `glyph` with.
    colr_glyph: GlyphIndex,
    transform: struct { paint: usize, m: Affine },
    composite: struct { source: usize, mode: Mode, backdrop: usize },
};

/// The palette's color, its alpha times `alpha`; `foreground` for the text's.
pub const Color = struct {
    palette_index: u16,
    alpha: f64,

    pub const foreground = 0xFFFF;
};

pub const Extend = enum { pad, repeat, reflect };

/// A gradient's colors along its line.
pub const ColorLine = struct {
    r: Reader,
    extend: Extend,
    count: u16,
    first: usize,
    stride: usize,

    pub const Stop = struct { offset: f64, color: Color };

    pub fn stop(self: ColorLine, i: usize) Reader.Error!Stop {
        const at = self.first + i * self.stride;
        return .{ .offset = try self.r.f2dot14(at), .color = .{ .palette_index = try self.r.int(u16, at + 2), .alpha = try self.r.f2dot14(at + 4) } };
    }
};

/// The compositing and blending modes, in the order of their numbers.
pub const Mode = enum(u8) {
    clear,
    src,
    dest,
    src_over,
    dest_over,
    src_in,
    dest_in,
    src_out,
    dest_out,
    src_atop,
    dest_atop,
    xor,
    plus,
    screen,
    overlay,
    darken,
    lighten,
    color_dodge,
    color_burn,
    hard_light,
    soft_light,
    difference,
    exclusion,
    multiply,
    hsl_hue,
    hsl_saturation,
    hsl_color,
    hsl_luminosity,
};

pub fn read(r: Reader, p: usize) Error!Paint {
    const format = try r.int(u8, p);
    // each static format's variable form follows it
    return switch (format) {
        1 => .{ .layers = .{ .count = try r.int(u8, p + 1), .first = try r.int(u32, p + 2) } },
        2, 3 => .{ .solid = .{ .palette_index = try r.int(u16, p + 1), .alpha = try r.f2dot14(p + 3) } },
        4, 5 => .{ .linear = .{
            .line = try colorLine(r, p, format == 5),
            .p0 = try point(r, p + 4),
            .p1 = try point(r, p + 8),
            .p2 = try point(r, p + 12),
        } },
        6, 7 => .{ .radial = .{
            .line = try colorLine(r, p, format == 7),
            .c0 = try point(r, p + 4),
            .r0 = @floatFromInt(try r.int(u16, p + 8)),
            .c1 = try point(r, p + 10),
            .r1 = @floatFromInt(try r.int(u16, p + 14)),
        } },
        8, 9 => .{
            .sweep = .{
                .line = try colorLine(r, p, format == 9),
                .center = try point(r, p + 4),
                // kept less 1, so that they reach from 0 to 360
                .start = (try r.f2dot14(p + 8) + 1) * 180,
                .end = (try r.f2dot14(p + 10) + 1) * 180,
            },
        },
        10 => .{ .glyph = .{ .paint = p + try r.int(u24, p + 1), .glyph = @fromBackingInt(try r.int(u16, p + 4)) } },
        11 => .{ .colr_glyph = @fromBackingInt(try r.int(u16, p + 1)) },
        12...31 => .{ .transform = .{ .paint = p + try r.int(u24, p + 1), .m = try transform(r, p, format & ~@as(u8, 1)) } },
        32 => .{ .composite = .{
            .source = p + try r.int(u24, p + 1),
            .mode = std.enums.fromInt(Mode, try r.int(u8, p + 4)) orelse return error.PaintInvalid,
            .backdrop = p + try r.int(u24, p + 5),
        } },
        else => error.PaintInvalid,
    };
}

fn point(r: Reader, at: usize) Reader.Error!V2 {
    return .{ try r.fword(at), try r.fword(at + 2) };
}

fn colorLine(r: Reader, p: usize, variable: bool) Error!ColorLine {
    const at = p + try r.int(u24, p + 1);
    return .{
        .r = r,
        .extend = std.enums.fromInt(Extend, try r.int(u8, at)) orelse .pad,
        .count = try r.int(u16, at + 1),
        .first = at + 3,
        .stride = if (variable) 10 else 6,
    };
}

/// The matrix of the transforming paint of static `format` at `p`.
fn transform(r: Reader, p: usize, format: u8) Error!Affine {
    return switch (format) {
        12 => m: {
            const t = p + try r.int(u24, p + 4);
            break :m .{ .a = try r.fixed(t), .b = try r.fixed(t + 4), .c = try r.fixed(t + 8), .d = try r.fixed(t + 12), .e = try r.fixed(t + 16), .f = try r.fixed(t + 20) };
        },
        14 => .translate(try r.fword(p + 4), try r.fword(p + 6)),
        16 => .scale(try r.f2dot14(p + 4), try r.f2dot14(p + 6)),
        18 => around(.scale(try r.f2dot14(p + 4), try r.f2dot14(p + 6)), try point(r, p + 8)),
        20 => uniform(try r.f2dot14(p + 4)),
        22 => around(uniform(try r.f2dot14(p + 4)), try point(r, p + 6)),
        24 => .rotate(180 * try r.f2dot14(p + 4)),
        26 => around(.rotate(180 * try r.f2dot14(p + 4)), try point(r, p + 6)),
        28 => skew(try r.f2dot14(p + 4), try r.f2dot14(p + 6)),
        30 => around(skew(try r.f2dot14(p + 4), try r.f2dot14(p + 6)), try point(r, p + 8)),
        else => error.PaintInvalid,
    };
}

fn uniform(s: f64) Affine {
    return .scale(s, s);
}

/// Counterclockwise angles, in half turns, each axis leaning by its own.
fn skew(x: f64, y: f64) Affine {
    return .{ .b = Affine.skewY(180 * y).b, .c = -Affine.skewX(180 * x).c };
}

/// `m` with `center` left in place.
fn around(m: Affine, center: V2) Affine {
    return Affine.translate(center[0], center[1]).after(m).after(.translate(-center[0], -center[1]));
}
