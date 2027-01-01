//! A font for the TrueType writer, as plain data.

const std = @import("std");

/// A point of a contour, in font units.
pub const Point = struct {
    x: i16,
    y: i16,
    on_curve: bool = true,
};

pub const Glyph = struct {
    /// The glyph's name in `post`: printable ASCII, at most 63 bytes.
    name: []const u8,
    advance: u16,
    /// Closed contours of quadratic curves, as `glyf` keeps them.
    contours: []const []const Point = &.{},
    codepoints: []const u21 = &.{},
};

/// The `name` table's strings (platform 3, US English).
pub const Names = struct {
    family: []const u8,
    subfamily: []const u8 = "Regular",
    unique: []const u8,
    full: []const u8,
    /// "Version 1.0" and the like.
    version: []const u8,
    /// Printable ASCII without spaces or `[](){}<>/%`, at most 63 bytes.
    postscript: []const u8,
    copyright: ?[]const u8 = null,
    description: ?[]const u8 = null,
    vendor_url: ?[]const u8 = null,
    license: ?[]const u8 = null,
    license_url: ?[]const u8 = null,
};

pub const Font = struct {
    names: Names,
    units_per_em: u16 = 1000,
    ascent: i16,
    /// Below the baseline: zero or negative.
    descent: i16,
    line_gap: i16 = 0,
    /// `head`'s fontRevision, 16.16.
    revision: u32 = 0x10000,
    /// `head`'s created and modified dates, in seconds since 1904; fixed by
    /// the caller so that the same font gives the same bytes.
    date: i64 = 0,
    weight_class: u16 = 400,
    vendor: [4]u8 = "    ".*,
    /// Glyph 0 first, the missing glyph, which no code point maps to.
    glyphs: []const Glyph,
};

pub const Error = std.mem.Allocator.Error || error{
    NoGlyphs,
    TooManyGlyphs,
    TooManyContours,
    TooManyPoints,
    CoordinateOutOfRange,
    CodepointInvalid,
    CodepointTwice,
    MissingGlyphMapped,
    GlyphNameInvalid,
    NameInvalid,
    TableTooLarge,
};

/// A glyph's box in font units; all zero for an empty glyph.
pub const Box = struct {
    x_min: i16 = 0,
    y_min: i16 = 0,
    x_max: i16 = 0,
    y_max: i16 = 0,
};
