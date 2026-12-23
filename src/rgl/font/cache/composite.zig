//! A composite font: one font's face with some codepoints drawn by glyphs
//! of other fonts, as one tag. Each such glyph is drawn at the same em and
//! moved up or down so that the middle of its font's em box (between the
//! ascent and the descent) is the composite's: icons of several icon
//! fonts, each designed in its own em box, line up in one run.

const std = @import("std");
const types = @import("types.zig");
const Cache = @import("Cache.zig");
const Face = @import("Face.zig");

/// One codepoint of a composite font: the glyph of `source` in `font`.
pub const Mapping = struct {
    codepoint: u21,
    font: types.Tag,
    source: u21,
};

pub const Error = Face.Error || error{DuplicateCodepoint};

/// A new tag that is `base`'s font but for the codepoints of `mappings`,
/// each the glyph of its source in its font. A mapping's font is taken as
/// its own file: the parts of a composite font named there do not apply.
/// Panics on a tag the cache did not make.
pub fn fromMappings(self: *Cache, base: types.Tag, mappings: []const Mapping) Error!types.Tag {
    const base_face = self.faceOf(base);
    const parts = try self.gpa.alloc(Face.Part, mappings.len);
    var parts_owned = true;
    defer if (parts_owned) self.gpa.free(parts);
    for (parts, mappings) |*p, m| {
        const face = self.faceOf(m.font);
        p.* = .{ .codepoint = m.codepoint, .face = face, .source = m.source, .rise = base_face.emMiddle() - face.emMiddle() };
    }
    std.mem.sort(Face.Part, parts, {}, lessThan);
    if (parts.len > 1) for (parts[1..], parts[0 .. parts.len - 1]) |p, prev| {
        if (p.codepoint == prev.codepoint) return error.DuplicateCodepoint;
    };
    const face = try Face.create(self.gpa, base_face.data, false, "");
    face.parts = parts;
    parts_owned = false;
    errdefer face.destroy(self.gpa);
    return self.addFace(face);
}

fn lessThan(_: void, a: Face.Part, b: Face.Part) bool {
    return a.codepoint < b.codepoint;
}
