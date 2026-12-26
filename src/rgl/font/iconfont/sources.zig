//! A set's glyphs as outlines in the set's own units, y up, with the
//! metrics the fit needs: from a TrueType or CFF font (by code point or
//! `post` name), or from an SVG file whose view box is the em.

const std = @import("std");
const types = @import("types.zig");
const Sfnt = @import("../sfnt/Sfnt.zig");
const outline = @import("../outline/__root__.zig");
const svg = @import("../../svg/__root__.zig");
const sfnt_types = @import("../sfnt/types.zig");

const Allocator = std.mem.Allocator;
const GlyphIndex = sfnt_types.GlyphIndex;

/// A source glyph and its em.
pub const Glyph = struct {
    outline: outline.Outline,
    units_per_em: f64,
    ascent: f64,
    descent: f64,
    advance: f64,
};

/// The sets' files, each read once.
pub const Sources = struct {
    arena: Allocator,
    loader: types.Loader,
    fonts: std.StringHashMapUnmanaged(Sfnt) = .empty,

    /// The glyph `g` of `set`, its cubic curves within `bound_per_em` of
    /// the source's em.
    pub fn glyph(self: *Sources, set: types.Set, g: types.Glyph, bound_per_em: f64, diag: *types.Diagnostic) types.Error!Glyph {
        switch (g) {
            .codepoint, .name => {
                const file = set.file orelse return error.SetSourceMissing;
                const font = try self.openFont(file, diag);
                const index = switch (g) {
                    .codepoint => |cp| font.getGlyphIndex(cp),
                    .name => |n| byName(font, n),
                    .svg => unreachable,
                } orelse return error.GlyphNotFound;
                const vs = font.glyphShape(self.arena, index) catch return error.FontInvalid;
                const h = font.hhea orelse return error.FontInvalid;
                const head = font.head orelse return error.FontInvalid;
                const upem: f64 = @floatFromInt(head.unitsPerEm());
                return .{
                    .outline = try outline.fromVertices(self.arena, vs, bound_per_em * upem),
                    .units_per_em = upem,
                    .ascent = @floatFromInt(h.ascent()),
                    .descent = @floatFromInt(h.descent()),
                    .advance = @floatFromInt(font.getGlyphMetrics(index).advance_width),
                };
            },
            .svg => |name| {
                const dir = set.dir orelse return error.SetSourceMissing;
                // the same path on every system, for the loader and the dependency file
                const path = try self.arena.print("{s}/{s}", .{ dir, name });
                const subject = diag.subject;
                diag.subject = path;
                const data = try self.loader.read(self.arena, path);
                var img = try svg.Image.read(self.arena, data, &diag.svg);
                diag.subject = subject;
                const v = img.view;
                // the view box's top left at (0, height), y up
                const m: outline.Affine = .{ .d = -1, .e = -v.x, .f = v.y + v.height };
                return .{
                    .outline = try img.outlineOf(self.arena, m, bound_per_em * v.height),
                    .units_per_em = v.height,
                    .ascent = v.height,
                    .descent = 0,
                    .advance = v.width,
                };
            },
        }
    }

    fn openFont(self: *Sources, file: []const u8, diag: *types.Diagnostic) types.Error!Sfnt {
        if (self.fonts.get(file)) |f| return f;
        const subject = diag.subject;
        diag.subject = file;
        const data = try self.loader.read(self.arena, file);
        const f = Sfnt.init(self.arena, data, .{}) catch return error.FontInvalid;
        diag.subject = subject;
        try self.fonts.put(self.arena, file, f);
        return f;
    }
};

/// The glyph named `name` in `post` (version 2.0, its own names only).
fn byName(font: Sfnt, name: []const u8) ?GlyphIndex {
    const post = font.post orelse return null;
    const v = post.version();
    if (v.major != 2 or v.minor != 0) return null;
    const n = post.numGlyphs();
    const strings = post.stringData();
    // the Pascal strings, in order: index 258 + i is the i-th
    for (0..n) |g| {
        const idx = post.getGlyphNameIndex(g);
        if (idx < 258) continue;
        var at: usize = 0;
        var i: usize = 0;
        while (i < idx - 258) : (i += 1) {
            if (at >= strings.len) return null;
            at += 1 + strings[at];
        }
        if (at >= strings.len) return null;
        const len = strings[at];
        if (at + 1 + len > strings.len) return null;
        if (std.mem.eql(u8, strings[at + 1 ..][0..len], name)) return @fromBackingInt(@intCast(g));
    }
    return null;
}
