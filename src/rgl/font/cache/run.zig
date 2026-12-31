//! A string as a run of pieces: one per codepoint, or per emoji of several,
//! each its glyph's part of a page and its advance; cached per style for the
//! frame (and, without whole-pixel advances, per pen it starts at) unless it
//! holds a tab, whose advance depends on where the run starts, or the
//! cache's features replace one of its glyphs. A ligature is drawn at its
//! first character; the characters it took draw nothing, and every
//! character keeps its own glyph's advance. A combining mark advances
//! nothing and is drawn over the character before it (`marks`).
//!
//! After `fnt_run_from_string` (`src/font_cache/font_cache.c`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const types = @import("types.zig");
const Cache = @import("Cache.zig");
const sequence = @import("sequence.zig");
const emoji = @import("../shape/emoji.zig");
const utf8 = @import("../shape/utf8.zig");
const GlyphCache = @import("../render/GlyphCache.zig");
const Face = @import("Face.zig");
const Alternates = @import("Alternates.zig");
const Style = @import("Style.zig");
const marks = @import("marks.zig");
const GlyphIndex = @import("../sfnt/types.zig").GlyphIndex;

const Bounds = @import("../../rect.zig").Bounds;
const PointF32 = @import("../../geometry.zig").PointF32;

/// The run of `string` in `tag`'s font at `size` points; a tab advances to
/// the next multiple of `tab_size_px` counted from `base_align_px`. Without
/// whole-pixel advances, `base_align_px` is also where the run starts in a
/// line drawn from a whole pixel, which the glyphs' phases follow. The run
/// is valid until the cache's next `frame` or `reset`. Panics on a tag the
/// cache did not make.
pub fn fromString(self: *Cache, tag: types.Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8) Cache.Error!types.Run {
    return fromStringIn(self, tag, size, base_align_px, tab_size_px, flags, string, null);
}

/// `fromString`, the cache's features looking at `context`, the line
/// around `string`, where `flags` asks for them; at `string` alone
/// where `context` is null or does not hold it.
pub fn fromStringIn(self: *Cache, tag: types.Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8, context: ?types.Context) Cache.Error!types.Run {
    const face = self.faceOf(tag);
    const style = try self.styleOf(tag, size, flags);
    const arena = self.frame_arena.allocator();
    if (style.run_frame != self.frame_index) {
        // the last frame's map went with the arena
        style.runs = .empty;
        style.run_frame = self.frame_index;
    }
    const alternates = if (flags.features) try alternatesOf(self, face, string, context) else &.{};
    const whole = flags.whole_pixel_advance;
    const key: Style.RunKey = .{ .string = string, .base_bits = if (whole) 0 else @bitCast(base_align_px) };
    if (alternates.len == 0) if (style.runs.get(key)) |r| return r;

    // at most one piece per byte
    var pieces: std.ArrayList(types.Piece) = try .initCapacity(arena, string.len);
    var dim: PointF32 = .zero;
    var align_px = base_align_px;
    var cacheable = alternates.len == 0;
    var i: usize = 0;
    // which character of `alternates`
    var k: usize = 0;
    // the last character drawn that is not a mark, which marks go over
    var base_x = base_align_px;
    var base_w: f32 = 0;
    var has_base = false;
    while (i < string.len) {
        const d = utf8.decode(string[i..]);
        // the selectors, joiners and the like that make one emoji of several
        // characters all start with such a byte
        if (i + d.size < string.len and string[i + d.size] >= 0xE2) if (emoji.sequence(string[i..])) |seq| {
            base_x = align_px;
            for (try sequence.partsOf(self, style, face, string[i..][0..seq.len], seq.presentation)) |part| {
                pieces.appendAssumeCapacity(pieceAt(part.glyph, part.glyph.advance, part.len, align_px, whole));
                align_px += part.glyph.advance;
                dim.x += part.glyph.advance;
                if (part.glyph.rect.w > 0) dim.y = @max(dim.y, style.lineRasterHeight());
            }
            base_w = align_px - base_x;
            has_base = true;
            i += seq.len;
            k += codepointCount(string[i - seq.len .. i]);
            continue;
        };
        i += d.size;
        const is_tab = d.codepoint == '\t';
        if (is_tab) cacheable = false;
        const alternate: GlyphIndex = if (k < alternates.len and !is_tab) alternates[k] else .notdef;
        k += 1;
        if (alternate == .notdef) if (d.codepoint) |cp| if (marks.isMark(cp)) {
            if (!has_base) {
                // none in the run: over a space's width before it
                base_w = (try self.glyphOf(style, face, ' ', 0)).advance;
                base_x = align_px - base_w;
                has_base = true;
            }
            const g = try markGlyph(self, style, face, cp, base_x, base_w, whole);
            pieces.appendAssumeCapacity(g.piece(d.size, align_px, whole));
            if (g.glyph.rect.w > 0) dim.y = @max(dim.y, style.lineRasterHeight());
            continue;
        };
        const phase = if (whole) 0 else Style.Phase.of(align_px).phase;
        // a character an alternate replaces gives only its advance
        const own = try self.glyphOf(style, face, if (is_tab) ' ' else d.codepoint, if (alternate == .notdef) phase else 0);
        var g = own;
        if (alternate == Alternates.joined) {
            g = .{};
        } else if (alternate != .notdef) {
            g = try self.alternateGlyph(style, face, alternate, 1 + joinedAt(alternates, k), phase);
        }
        var advance = own.advance;
        if (is_tab) advance = tabAdvance(own.advance, align_px, tab_size_px, whole);
        base_x = align_px;
        base_w = advance;
        has_base = true;
        pieces.appendAssumeCapacity(pieceAt(g, advance, d.size, align_px, whole));
        align_px += advance;
        dim.x += advance;
        if (g.rect.w > 0) dim.y = @max(dim.y, style.lineRasterHeight());
    }
    const r: types.Run = .{
        .pieces = pieces.items,
        .dim = dim,
        .ascent = style.metrics.ascent,
        .descent = style.metrics.descent,
    };
    if (cacheable) try style.runs.put(arena, .{ .string = try arena.dupe(u8, string), .base_bits = key.base_bits }, r);
    return r;
}

const Mark = struct {
    glyph: GlyphCache.Glyph,
    /// Where its pen is in the line.
    pen: f32,

    /// Its piece, of no advance, in a run whose pen is at `at`.
    fn piece(self: Mark, decode_size: u16, at: f32, whole: bool) types.Piece {
        var p = pieceAt(self.glyph, 0, decode_size, self.pen, whole);
        p.offset.x += self.pen - at;
        return p;
    }
};

/// The combining mark `cp` over a character drawn from `base_x`, `base_w`
/// wide, at the phase of where its pen goes; on a whole pixel with
/// whole-pixel advances.
fn markGlyph(self: *Cache, style: *Style, face: *Face, cp: u21, base_x: f32, base_w: f32, whole: bool) Cache.Error!Mark {
    const g0 = try self.glyphOf(style, face, cp, 0);
    const pen = marks.penOver(g0.advance, @floatFromInt(g0.bearing_x), @floatFromInt(g0.rect.w), base_x, base_w);
    if (whole) return .{ .glyph = g0, .pen = @round(pen) };
    const g = try self.glyphOf(style, face, cp, Style.Phase.of(pen).phase);
    return .{ .glyph = g, .pen = pen };
}

/// How many characters from `k` a ligature before took.
fn joinedAt(alternates: []const GlyphIndex, k: usize) usize {
    var n: usize = 0;
    while (k + n < alternates.len and alternates[k + n] == Alternates.joined) n += 1;
    return n;
}

/// The glyphs of `string`'s characters, from its first, that the cache's
/// features replace in its line; empty where none are.
fn alternatesOf(self: *Cache, face: *Face, string: []const u8, context: ?types.Context) Cache.Error![]const GlyphIndex {
    var line = string;
    var start: usize = 0;
    if (context) |c| if (c.start <= c.line.len and c.line.len - c.start >= string.len and std.mem.eql(u8, c.line[c.start..][0..string.len], string)) {
        line = c.line;
        start = c.start;
    };
    const tags = self.features();
    if (tags.len == 0) return &.{};
    const all = try face.alternates.glyphsOf(self.gpa, &face.sfnt, tags, line);
    if (all.len == 0) return &.{};
    const before = codepointCount(line[0..start]);
    return all[@min(before, all.len)..];
}

/// The characters of `s` as `utf8.decode` reads them.
fn codepointCount(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += utf8.decode(s[i..]).size;
    return n;
}

/// A tab's advance from `align_px` to the next multiple of `tab_size_px`,
/// whole pixels apart with whole-pixel advances; a space's, `space`, where
/// the tab size is 0, where the reference divides by it.
fn tabAdvance(space: f32, align_px: f32, tab_size_px: f32, whole: bool) f32 {
    if (whole) {
        const tab = @floor(tab_size_px);
        return if (tab > 0) tab - @rem(@floor(align_px), tab) else space;
    }
    if (tab_size_px <= 0) return space;
    // a pen short of a stop by float error is at it
    const stops = @floor(align_px / tab_size_px + 1e-4);
    return (stops + 1) * tab_size_px - align_px;
}

/// The piece of `g` with its pen at `pen` in its line. Without whole-pixel
/// advances its offset takes the pen's fraction off, so that its pixels,
/// shifted by the phase nearest the pen, land on a whole pixel; a glyph not
/// rasterized per phase lands on the nearest.
fn pieceAt(g: GlyphCache.Glyph, advance: f32, decode_size: u16, pen: f32, whole: bool) types.Piece {
    var p = pieceOf(g, advance, decode_size);
    if (!whole) {
        const at: Style.Phase = if (Cache.isPhased(g)) .of(pen) else .{ .whole = @round(pen), .phase = 0 };
        p.offset.x += at.whole - pen;
    }
    return p;
}

fn pieceOf(g: GlyphCache.Glyph, advance: f32, decode_size: u16) types.Piece {
    return .{
        .texture = g.page,
        .subrect = if (g.page == null) .{} else subrect(g.rect),
        .offset = .{ .x = @floatFromInt(g.bearing_x), .y = @floatFromInt(g.bearing_y) },
        .advance = advance,
        .decode_size = decode_size,
        .colored = g.colored,
    };
}

fn subrect(r: GlyphCache.PixelRect) Bounds {
    const x: f32 = @floatFromInt(r.x);
    const y: f32 = @floatFromInt(r.y);
    return .{ .min = .{ .x = x, .y = y }, .max = .{ .x = x + @as(f32, @floatFromInt(r.w)), .y = y + @as(f32, @floatFromInt(r.h)) } };
}
