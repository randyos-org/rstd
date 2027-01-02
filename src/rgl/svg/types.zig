//! What an SVG file is read into: filled shapes of pen moves in the file's
//! user units, its view box, and what refused it.

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;

const V2 = outline.V2;

/// One pen move, in the file's user units, its element's transforms applied.
pub const Command = union(enum) {
    move: V2,
    line: V2,
    /// A control and the end.
    quad: [2]V2,
    /// Two controls and the end.
    cubic: [3]V2,
    close,
};

pub const FillRule = enum { nonzero, evenodd };

/// One element's filled area.
pub const Shape = struct {
    rule: FillRule,
    commands: []const Command,
};

/// The root's `viewBox`, or its width and height from the origin.
pub const View = struct {
    x: f64 = 0,
    y: f64 = 0,
    width: f64,
    height: f64,
};

/// What a refusal was about: the element or attribute found, and the byte
/// of the file after which it was found.
pub const Diagnostic = struct {
    found: []const u8 = "",
    offset: usize = 0,
};

pub const Error = std.mem.Allocator.Error || error{
    XmlInvalid,
    DtdUnsupported,
    NoSvgElement,
    SizeMissing,
    ViewBoxInvalid,
    NumberInvalid,
    PathInvalid,
    TransformInvalid,
    StrokeUnsupported,
    GradientUnsupported,
    ClipPathUnsupported,
    MaskUnsupported,
    FilterUnsupported,
    OpacityUnsupported,
    UseUnsupported,
    TextUnsupported,
    ImageUnsupported,
    StyleSheetUnsupported,
    ElementUnsupported,
};
