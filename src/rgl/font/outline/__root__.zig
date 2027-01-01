//! Glyph outlines for writing fonts (rstd N322): contours of quadratic
//! curves, as TrueType keeps them, built from a font's glyphs (CFF's cubic
//! curves made quadratic) or by pen moves, moved by affine transforms, and
//! made the TrueType writer's contours.

const types = @import("types.zig");
const transform = @import("transform.zig");
const cubic = @import("cubic.zig");
const truetype = @import("truetype.zig");
const vertices = @import("vertices.zig");

pub const V2 = types.V2;
pub const Point = types.Point;
pub const Outline = types.Outline;
pub const Box = types.Box;
pub const Builder = @import("Builder.zig");
pub const Affine = transform.Affine;
pub const Segment = transform.Segment;
pub const apply = transform.apply;
pub const box = transform.box;
pub const segments = transform.segments;
pub const Quad = cubic.Quad;
pub const max_quads = cubic.max_quads;
pub const toQuads = cubic.toQuads;
pub const fromVertices = vertices.fromVertices;
pub const toTrueType = truetype.contours;
pub const freeTrueType = truetype.free;
pub const TrueTypeError = truetype.Error;

test {
    _ = @import("_test/outline.zig");
    _ = @import("_test/cubic.zig");
}
