//! What the interface measures text with: a string's size, the width of a
//! column, the byte nearest an x offset, and a string wrapped to a width.
//! Each lays the text out as a run without raster flags, as the reference
//! does, but for the advance of the flags of the text measured
//! (`RasterFlags.whole_pixel_advance`), so that what is measured is what is
//! drawn; panics on a tag the cache did not make.
//!
//! After `fnt_dim_from_tag_size_string`, `fnt_dim_from_tag_size_string_list`,
//! `fnt_column_size_from_tag_size`, `fnt_char_pos_from_tag_size_string_p`
//! and `fnt_wrapped_string_lines_from_font_size_string_max`
//! (`src/font_cache/font_cache.c`), commit d33d0a49 of EpicGames/raddebugger;
//! MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const Cache = rstd.rgl.font.cache.Cache;

const Allocator = std.mem.Allocator;
const PointF32 = rstd.rgl.geometry.PointF32;
const Tag = types.Tag;

/// The flags text drawn with `flags` is measured with.
fn measured(flags: types.RasterFlags) types.RasterFlags {
    return .{ .whole_pixel_advance = flags.whole_pixel_advance };
}

/// `fnt_dim_from_tag_size_string`
pub fn dimFromString(self: *Cache, tag: Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8) Cache.Error!PointF32 {
    return (try self.runFromString(tag, size, base_align_px, tab_size_px, measured(flags), string)).dim;
}

/// The widths added, the heights' largest (`fnt_dim_from_tag_size_string_list`).
pub fn dimFromStrings(self: *Cache, tag: Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, strings: []const []const u8) Cache.Error!PointF32 {
    var sum: PointF32 = .zero;
    for (strings) |s| {
        const d = try dimFromString(self, tag, size, base_align_px, tab_size_px, flags, s);
        sum.x += d.x;
        sum.y = @max(sum.y, d.y);
    }
    return sum;
}

/// The advance of "H" (`fnt_column_size_from_tag_size`).
pub fn columnSize(self: *Cache, tag: Tag, size: f32, flags: types.RasterFlags) Cache.Error!f32 {
    return (try dimFromString(self, tag, size, 0, 0, flags, "H")).x;
}

/// The byte offset of the piece boundary nearest `x` pixels from the
/// string's start (`fnt_char_pos_from_tag_size_string_p`); the last where
/// several are at one place.
pub fn charPosFromX(self: *Cache, tag: Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8, x: f32) Cache.Error!usize {
    const r = try self.runFromString(tag, size, base_align_px, tab_size_px, measured(flags), string);
    var best_bytes: usize = 0;
    var best_px = std.math.inf(f32);
    var off_bytes: usize = 0;
    var off_px: f32 = 0;
    for (0..r.pieces.len + 1) |i| {
        const d = @abs(off_px - x);
        // past a piece of no advance (a combining mark), not before it
        if (d < best_px or (d == best_px and i > 0 and r.pieces[i - 1].advance == 0)) {
            best_bytes = off_bytes;
            best_px = d;
        }
        if (i < r.pieces.len) {
            off_px += r.pieces[i].advance;
            off_bytes += r.pieces[i].decode_size;
        }
    }
    return best_bytes;
}

/// Where a place in a string is drawn.
pub const Place = struct {
    /// In pixels from the string's start.
    x: f32,
    /// Within a character drawn as one of several codepoints (an emoji), at
    /// whose start `x` is.
    inside: bool = false,
};

/// Where the byte offset `pos` of `string` is, the reverse of
/// `charPosFromX`. Beyond the reference, which measures the string cut there.
pub fn placeOf(self: *Cache, tag: Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8, pos: usize) Cache.Error!Place {
    const r = try self.runFromString(tag, size, base_align_px, tab_size_px, measured(flags), string);
    var at: usize = 0;
    var x: f32 = 0;
    for (r.pieces) |p| {
        if (at >= pos) break;
        at += p.decode_size;
        if (at > pos) return .{ .x = x, .inside = true };
        x += p.advance;
    }
    return .{ .x = x };
}

/// `string` broken into lines narrower than `max` pixels, at spaces where
/// it can and inside a word wider than a line; each line is a slice of
/// `string` without its outer whitespace, the list allocated from `arena`
/// (`fnt_wrapped_string_lines_from_font_size_string_max`). Unlike the
/// reference, a string ending in whitespace keeps its last line.
pub fn wrappedLines(self: *Cache, arena: Allocator, tag: Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: types.RasterFlags, string: []const u8, max: f32) Cache.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    const pieces = (try self.runFromString(tag, size, base_align_px, tab_size_px, measured(flags), string)).pieces;
    var off_px: f32 = 0;
    var off_bytes: usize = 0;
    var line_start: usize = 0;
    var line_end: usize = 0;
    var seeking_word_end = false;
    var word_start_px: f32 = 0;
    var word_start_piece: usize = 0;
    var word_start_bytes: usize = 0;
    // one past the last piece stands for the string's end
    var i: usize = 0;
    while (i <= pieces.len) {
        var next = i + 1;
        const at_end = i == pieces.len;
        const byte: u8 = if (off_bytes < string.len) string[off_bytes] else 0;
        const advance: f32 = if (at_end) 0 else pieces[i].advance;
        const decode_size: usize = if (at_end) 0 else pieces[i].decode_size;

        // past the last word: the rest is the last line
        if (at_end and !seeking_word_end) {
            try pushLine(arena, &lines, string[line_start..]);
            break;
        }

        var word_ended = false;
        if (at_end) {
            word_ended = true;
        } else if (!seeking_word_end and !std.ascii.isWhitespace(byte)) {
            seeking_word_end = true;
            word_start_bytes = off_bytes;
            word_start_piece = i;
            word_start_px = off_px;
        } else if (seeking_word_end and std.ascii.isWhitespace(byte)) {
            seeking_word_end = false;
            word_ended = true;
        }

        const is_illegal = off_px >= max;
        const is_next_illegal = off_px + advance >= max;

        // a legal word end extends the line
        if (word_ended and !is_illegal) line_end = off_bytes;

        if (is_next_illegal and word_start_px == 0) {
            // a word wider than a line: break inside it
            try pushLine(arena, &lines, string[line_start..off_bytes]);
            off_px = advance;
            line_start = off_bytes;
            line_end = off_bytes;
            word_start_px = 0;
            word_start_piece = i;
            word_start_bytes = off_bytes;
            off_bytes += decode_size;
        } else if (word_ended and (is_illegal or at_end)) {
            // an illegal word end: the line ends before the word
            try pushLine(arena, &lines, string[line_start..line_end]);
            line_start = line_end;
            if (is_illegal) {
                off_px = 0;
                word_start_px = 0;
                off_bytes = word_start_bytes;
                next = word_start_piece;
            }
        } else {
            off_px += advance;
            off_bytes += decode_size;
        }
        i = next;
    }
    return lines.items;
}

fn pushLine(arena: Allocator, lines: *std.ArrayList([]const u8), line: []const u8) Allocator.Error!void {
    const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
    if (trimmed.len != 0) try lines.append(arena, trimmed);
}
