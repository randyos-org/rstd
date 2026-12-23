//! A string as a run of pieces: one per codepoint, each its glyph's part
//! of a page and its advance; cached per style for the frame unless it
//! holds a tab, whose advance depends on where the run starts.
//!
//! After `fnt_run_from_string` (`src/font_cache/font_cache.c`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const types = @import("types.zig");
const Cache = @import("Cache.zig");

const GlyphCache = @import("../render/GlyphCache.zig");

const Bounds = @import("../../rect.zig").Bounds;
const PointF32 = @import("../../geometry.zig").PointF32;

/// The run of `string` in `tag`'s font at `size` points; a tab advances to
/// the next multiple of `tab_size_px` counted from `base_align_px`. The run
/// is valid until the cache's next `frame` or `reset`. Panics on a tag the
/// cache did not make.
pub fn fromString(self: *Cache, tag: types.Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8) Cache.Error!types.Run {
    const face = self.faceOf(tag);
    const style = try self.styleOf(tag, size, flags);
    const arena = self.frame_arena.allocator();
    if (style.run_frame != self.frame_index) {
        // the last frame's map went with the arena
        style.runs = .empty;
        style.run_frame = self.frame_index;
    }
    if (style.runs.get(string)) |r| return r;

    // at most one piece per byte
    var pieces: std.ArrayList(types.Piece) = try .initCapacity(arena, string.len);
    var dim: PointF32 = .zero;
    var align_px = base_align_px;
    var cacheable = true;
    var i: usize = 0;
    while (i < string.len) {
        const d = decode(string[i..]);
        i += d.size;
        const is_tab = d.codepoint == '\t';
        if (is_tab) cacheable = false;
        const g = try self.glyphOf(style, face, if (is_tab) ' ' else d.codepoint);
        var advance = g.advance;
        if (is_tab) {
            const tab = @floor(tab_size_px);
            // the reference divides by a tab size of 0; here a tab is a space then
            if (tab > 0) advance = tab - @rem(@floor(align_px), tab);
        }
        pieces.appendAssumeCapacity(.{
            .texture = g.page,
            .subrect = if (g.page == null) .{} else subrect(g.rect),
            .offset = .{ .x = @floatFromInt(g.bearing_x), .y = @floatFromInt(g.bearing_y) },
            .advance = advance,
            .decode_size = d.size,
            .colored = g.colored,
        });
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
    if (cacheable) try style.runs.put(arena, try arena.dupe(u8, string), r);
    return r;
}

pub const Decoded = struct {
    /// Null for a byte that does not start valid UTF-8.
    codepoint: ?u21,
    size: u16,
};

/// The first codepoint of `s`, which is not empty.
pub fn decode(s: []const u8) Decoded {
    const invalid: Decoded = .{ .codepoint = null, .size = 1 };
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return invalid;
    if (n > s.len) return invalid;
    const cp = std.unicode.utf8Decode(s[0..n]) catch return invalid;
    return .{ .codepoint = cp, .size = n };
}

fn subrect(r: GlyphCache.PixelRect) Bounds {
    const x: f32 = @floatFromInt(r.x);
    const y: f32 = @floatFromInt(r.y);
    return .{ .min = .{ .x = x, .y = y }, .max = .{ .x = x + @as(f32, @floatFromInt(r.w)), .y = y + @as(f32, @floatFromInt(r.h)) } };
}
