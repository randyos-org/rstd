//! The `post` table, version 2.0: glyph 0 is `.notdef` of the Macintosh
//! names, every other glyph has a name of its own, as svg2ttf writes it
//! (fontello/svg2ttf `lib/ttf/tables/post.js`, MIT, Copyright (C) 2013-2015
//! by Vitaly Puzrin).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

/// The first index past the 258 Macintosh names.
const first_custom = 258;

pub fn build(gpa: Allocator, glyphs: []const types.Glyph) types.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    try bytes.appendIntBE(gpa, &out, u32, 0x00020000);
    try bytes.appendIntBE(gpa, &out, u32, 0); // italicAngle
    try bytes.appendIntBE(gpa, &out, i16, 0); // underlinePosition
    try bytes.appendIntBE(gpa, &out, i16, 0); // underlineThickness
    for (0..5) |_| try bytes.appendIntBE(gpa, &out, u32, 0); // isFixedPitch, the memory fields
    try bytes.appendIntBE(gpa, &out, u16, glyphs.len);
    for (0..glyphs.len) |i| try bytes.appendIntBE(gpa, &out, u16, if (i == 0) 0 else first_custom + i - 1);
    for (glyphs[1..]) |g| {
        try checkName(g.name);
        try out.append(gpa, @intCast(g.name.len));
        try out.appendSlice(gpa, g.name);
    }
    return out;
}

/// A glyph name: 1 to 63 bytes of letters, digits, `.` and `_`, as the
/// OpenType `post` table recommends, not starting with a digit.
fn checkName(name: []const u8) types.Error!void {
    if (name.len == 0 or name.len > 63 or std.ascii.isDigit(name[0])) return error.GlyphNameInvalid;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '_') return error.GlyphNameInvalid;
}
