//! SVG files read as glyph outlines (rstd N323): enough of SVG for an icon
//! set's files, filled paths and shapes in groups with their transforms,
//! the root's view box as the glyph's box. See `read.zig` for what is
//! refused.

const types = @import("types.zig");

pub const Image = @import("Image.zig");
pub const Command = types.Command;
pub const FillRule = types.FillRule;
pub const Shape = types.Shape;
pub const View = types.View;
pub const Diagnostic = types.Diagnostic;
pub const Error = types.Error;
pub const parseTransform = @import("transform.zig").parse;

test {
    _ = @import("_test/path.zig");
    _ = @import("_test/svg.zig");
}
