//! An icon font's list, as its ZON file says it: the fonts to write, the
//! sets their glyphs come from, and each icon with its glyph.

const std = @import("std");
const write = @import("../sfnt/write/__root__.zig");
const svg = @import("../../svg/__root__.zig");

pub const List = struct {
    fonts: []const Font,
    sets: []const Set,
    icons: []const Icon,
};

/// A font to write, as `<file>.ttf` with `<file>.license.txt` beside it.
pub const Font = struct {
    file: []const u8,
    family: []const u8,
    version: []const u8 = "1.0",
    units_per_em: u16 = 1000,
    /// Fontello's em box: 850 above the baseline, 150 below.
    ascent: i16 = 850,
    descent: i16 = -150,
    copyright: ?[]const u8 = null,
    description: ?[]const u8 = null,
    url: ?[]const u8 = null,
};

/// How a source glyph is placed in the output em, as Fontello places the
/// glyphs of the fonts it repacks.
pub const Fit = struct {
    /// Times the ratio of the two ems.
    scale: f64 = 1,
    x: enum {
        /// Scaled from the source origin; the advance scaled too.
        origin,
        /// The ink starts at zero and the advance is its width.
        ink,
        /// The ink centered in an advance of one em.
        center,
    } = .origin,
    y: enum {
        /// The source em's middle on the output em's middle.
        em,
        /// The ink's middle on the output em's middle.
        ink,
    } = .em,
};

/// Where glyphs come from: a font file, or a folder of SVG files (whose
/// view box is a glyph's em), under the sources folder.
pub const Set = struct {
    id: []const u8,
    file: ?[]const u8 = null,
    dir: ?[]const u8 = null,
    fit: Fit = .{},
    title: []const u8,
    version: ?[]const u8 = null,
    author: ?[]const u8 = null,
    copyright: ?[]const u8 = null,
    license: []const u8,
    license_url: ?[]const u8 = null,
    homepage: ?[]const u8 = null,
    /// License texts to put in the license list, under the sources folder.
    license_files: []const []const u8 = &.{},
    /// Names a font made from the set may not take (a reserved font name).
    reserved_names: []const []const u8 = &.{},
    /// Attribution or other wording the set asks for.
    notes: ?[]const u8 = null,
};

pub const Glyph = union(enum) {
    codepoint: u21,
    /// A name of the font's `post` table.
    name: []const u8,
    /// A file in the set's folder.
    svg: []const u8,
};

pub const Icon = struct {
    /// The glyph's name in the output font.
    name: []const u8,
    /// Its code point there.
    code: u21,
    set: []const u8,
    glyph: Glyph,
    /// Instead of the set's.
    fit: ?Fit = null,
    /// The output font's file, if not the first font's.
    font: ?[]const u8 = null,
    /// A stand-in until the glyph meant is found.
    provisional: bool = false,
    note: ?[]const u8 = null,
};

/// What an error was about: the icon, set or file, and for a refused SVG
/// file what refused it.
pub const Diagnostic = struct {
    subject: []const u8 = "",
    svg: svg.Diagnostic = .{},
};

pub const LoadError = std.mem.Allocator.Error || error{SourceNotFound};

/// Reads the sources folder's file `path`, its bytes allocated in `arena`.
pub const Loader = struct {
    ctx: *anyopaque,
    readFn: *const fn (ctx: *anyopaque, arena: std.mem.Allocator, path: []const u8) LoadError![]const u8,

    pub fn read(self: Loader, arena: std.mem.Allocator, path: []const u8) LoadError![]const u8 {
        return self.readFn(self.ctx, arena, path);
    }
};

pub const Error = LoadError || write.Error || svg.Error || error{
    ListInvalid,
    NoFonts,
    FontUnknown,
    FontTwice,
    SetUnknown,
    SetTwice,
    SetSourceMissing,
    FontInvalid,
    GlyphNotFound,
    GlyphEmpty,
    IconNameTwice,
    IconCodeTwice,
    ReservedName,
};

/// One font written.
pub const Output = struct {
    file: []const u8,
    ttf: []const u8,
    license: []const u8,
};
