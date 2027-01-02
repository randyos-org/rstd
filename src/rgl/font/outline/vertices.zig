//! An outline from a font's glyph as rstd's reader decodes it
//! (`Sfnt.glyphShape`): TrueType's lines and quadratic curves as they are,
//! CFF's cubic curves made quadratic.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const Builder = rstd.rgl.font.outline.Builder;
const Vertex = rstd.rgl.font.sfnt.aux_types.Vertex;

const Allocator = std.mem.Allocator;
const V2 = types.V2;

pub fn fromVertices(gpa: Allocator, vertices: []const Vertex, error_bound: f64) Allocator.Error!types.Outline {
    var b: Builder = .init(gpa, error_bound);
    defer b.deinit();
    for (vertices) |v| {
        const p = xy(v.x, v.y);
        switch (v.type) {
            .vmove => try b.moveTo(p),
            .vline => try b.lineTo(p),
            .vcurve => try b.quadTo(xy(v.cx, v.cy), p),
            .vcubic => try b.cubicTo(xy(v.cx, v.cy), xy(v.cx1, v.cy1), p),
            _ => {},
        }
    }
    return b.finish();
}

fn xy(x: i16, y: i16) V2 {
    return .{ @floatFromInt(x), @floatFromInt(y) };
}
