//! Icon fonts made from a list (rstd N324), as Fontello makes them: each
//! icon's glyph taken from a font (TrueType or CFF) or an SVG file of its
//! set, placed in the em by the set's fit, written into one or more fonts
//! of just those glyphs, each with a list of the sets, their licenses and
//! the glyphs taken. `tools/iconfont.zig` runs it on a ZON list; the build
//! step is `buildutils.addIconFont`.

const std = @import("std");
const types = @import("types.zig");

pub const List = types.List;
pub const Font = types.Font;
pub const Fit = types.Fit;
pub const Set = types.Set;
pub const Glyph = types.Glyph;
pub const Icon = types.Icon;
pub const Diagnostic = types.Diagnostic;
pub const Loader = types.Loader;
pub const LoadError = types.LoadError;
pub const Error = types.Error;
pub const Output = types.Output;
pub const make = @import("make.zig").make;

/// The list in the ZON text `source`, allocated in `arena`; `diag` holds
/// the parser's message on `error.ListInvalid`.
pub fn parse(gpa: std.mem.Allocator, arena: std.mem.Allocator, source: [:0]const u8, diag: *std.zon.parse.Diagnostics) error{ OutOfMemory, ListInvalid }!List {
    return std.zon.parse.fromSlice(List, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = diag }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ParseZon => error.ListInvalid,
    };
}

test {
    _ = @import("_test/iconfont.zig");
}
