//! Text drawn as rectangles: each piece of a run is its glyph's part of an
//! atlas, placed from the pen on the baseline and tinted by the color, or in
//! its own colors where it has them.
//!
//! After `dr_truncated_fancy_run_list`,
//! `dr_truncated_fancy_run_fuzzy_matches`, `dr_text_run` and `dr_text`
//! (`src/draw/draw.h`, `draw.c`), and `Rng1U64` (`src/base/base_math.h`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

const std = @import("std");
const font = @import("../font/cache/__root__.zig");
const fancy = @import("fancy.zig");
const Bucket = @import("Bucket.zig");

const Allocator = std.mem.Allocator;
const Bounds = @import("../rect.zig").Bounds;
const PointF32 = @import("../geometry.zig").PointF32;
const RGBAf32 = @import("../color/__root__.zig").RGBAf32;

/// `run`'s pieces from `p`, a point on the baseline (`dr_text_run`).
pub fn textRun(self: *Bucket, arena: Allocator, p: PointF32, color: RGBAf32, run: font.Run) Allocator.Error!void {
    var advance: f32 = 0;
    for (run.pieces) |piece| {
        try drawPiece(self, arena, p, advance, piece, color);
        advance += piece.advance;
    }
}

/// `string` laid out by `cache` and drawn from `p` on the baseline
/// (`dr_text`). Panics on a tag `cache` did not make.
pub fn text(self: *Bucket, arena: Allocator, cache: *font.Cache, tag: font.Tag, size: f32, base_align_px: f32, tab_size_px: f32, flags: font.RasterFlags, p: PointF32, color: RGBAf32, string: []const u8) font.Error!void {
    const run = try cache.runFromString(tag, size, base_align_px, tab_size_px, flags, string);
    try textRun(self, arena, p, color, run);
}

/// `codepoint` over the whole of `cell`, on whole pixels, so that a line, a
/// block or a powerline separator meets those beside it; false, with
/// nothing drawn, for a character `font.cells` does not draw.
pub fn cellGlyph(self: *Bucket, arena: Allocator, cache: *font.Cache, codepoint: u21, cell: Bounds, color: RGBAf32) Allocator.Error!bool {
    const x = @round(cell.min.x);
    const y = @round(cell.min.y);
    const w: u16 = @intFromFloat(std.math.clamp(@round(cell.max.x) - x, 0, 1024));
    const h: u16 = @intFromFloat(std.math.clamp(@round(cell.max.y) - y, 0, 1024));
    const g = try cache.cellGlyph(codepoint, w, h) orelse return false;
    const page = g.page orelse return true;
    const src: Bounds = .fromPosSize(.{ .x = @floatFromInt(g.rect.x), .y = @floatFromInt(g.rect.y) }, .{ .x = @floatFromInt(g.rect.w), .y = @floatFromInt(g.rect.h) });
    _ = try self.img(arena, .fromPosSize(.{ .x = x, .y = y }, src.size()), src, page, color, 0, 0, 0);
    return true;
}

/// The runs of `list` from `p`, with their underlines and strikethroughs,
/// up to `max_x` pixels; when they are wider, cut short before
/// `trailer_run` (an ellipsis), drawn fading in the last run's color
/// (`dr_truncated_fancy_run_list`).
pub fn truncatedFancyRunList(self: *Bucket, arena: Allocator, p: PointF32, list: *const fancy.FRunList, max_x: f32, trailer_run: font.Run) Allocator.Error!void {
    const trailer_enabled = list.dim.x > max_x and trailer_run.dim.x < max_x;
    var advance: f32 = 0;
    var trailer_found = false;
    var last_color: RGBAf32 = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    runs: for (list.items.items) |fr| {
        var range_min: f32 = 100000;
        var range_max: f32 = 0;
        const pre_advance = advance;
        last_color = fr.color;
        for (fr.run.pieces) |piece| {
            if (trailer_enabled and advance + piece.advance > max_x - trailer_run.dim.x) {
                trailer_found = true;
                break;
            }
            if (!trailer_enabled and advance + piece.advance > max_x) break :runs;
            try drawPiece(self, arena, p, advance, piece, fr.color);
            advance += piece.advance;
            range_min = @min(pre_advance, range_min);
            range_max = @max(advance, range_max);
        }
        const descent = fr.run.descent;
        const ascent = fr.run.ascent;
        // the reference also underlines a run with no piece drawn, from 100000 back to 0
        if (fr.underline_thickness > 0 and range_min < range_max) {
            const y = p.y + descent + descent / 8;
            const line: Bounds = .{ .min = .{ .x = p.x + range_min, .y = y }, .max = .{ .x = p.x + range_max, .y = y + fr.underline_thickness } };
            _ = try self.rect(arena, line, fr.color, 0, 0, 0.8);
        }
        if (fr.strikethrough_thickness > 0) {
            const y = p.y + descent - ascent / 2;
            const line: Bounds = .{ .min = .{ .x = p.x + pre_advance, .y = y }, .max = .{ .x = p.x + advance, .y = y + fr.strikethrough_thickness } };
            _ = try self.rect(arena, line, fr.color, 0, 0, 1);
        }
        if (trailer_found) break;
    }

    if (trailer_found) {
        var color = last_color;
        for (trailer_run.pieces) |piece| {
            if (piece.texture != null) {
                try drawPiece(self, arena, p, advance, piece, color);
                color.a *= 0.5;
            }
            advance += piece.advance;
        }
    }
}

/// A range of bytes, the minimum inclusive (`Rng1U64`).
pub const RangeU64 = struct {
    min: u64 = 0,
    max: u64 = 0,

    /// Its ends in order (`r1u64`).
    pub fn of(a: u64, b: u64) RangeU64 {
        return .{ .min = @min(a, b), .max = @max(a, b) };
    }

    /// `contains_1u64`
    pub fn contains(self: RangeU64, x: u64) bool {
        return self.min <= x and x < self.max;
    }
};

/// A rounded rectangle in `color` behind the glyphs of each range of
/// `ranges`, bytes of the text of `list` drawn from `p`, up to `max_x`
/// pixels (`dr_truncated_fancy_run_fuzzy_matches`).
pub fn truncatedFancyRunFuzzyMatches(self: *Bucket, arena: Allocator, p: PointF32, list: *const fancy.FRunList, max_x: f32, ranges: []const RangeU64, color: RGBAf32) Allocator.Error!void {
    for (ranges) |range| {
        var lo: f32 = 100000;
        var hi: f32 = 0;
        var byte_off: u64 = 0;
        var advance: f32 = 0;
        var ascent: f32 = 0;
        var descent: f32 = 0;
        for (list.items.items) |fr| {
            ascent = fr.run.ascent;
            descent = fr.run.descent;
            for (fr.run.pieces) |piece| {
                if (range.contains(byte_off)) {
                    lo = @min(advance + piece.offset.x, lo);
                    hi = @max(advance + piece.advance, hi);
                }
                if (!fr.icon) byte_off += piece.decode_size;
                advance += piece.advance;
            }
        }
        if (lo >= hi) continue;
        var rect: Bounds = .{
            .min = .{ .x = p.x + lo - ascent / 4, .y = p.y - descent - ascent - ascent / 8 },
            .max = .{ .x = p.x + hi + ascent / 4, .y = p.y - descent - ascent + ascent / 8 + list.dim.y },
        };
        rect.min.x = @min(rect.min.x, p.x + max_x);
        rect.max.x = @min(rect.max.x, p.x + max_x);
        _ = try self.rect(arena, rect, color, (descent + ascent) / 4, 0, 1);
    }
}

/// One piece at `advance` past `p`, one drawn in its own colors with only
/// `color`'s alpha; nothing for a piece without a texture.
fn drawPiece(self: *Bucket, arena: Allocator, p: PointF32, advance: f32, piece: font.Piece, color: RGBAf32) Allocator.Error!void {
    const texture = piece.texture orelse return;
    const size = piece.subrect.size();
    if (size.x == 0 or size.y == 0) return;
    const x = p.x + piece.offset.x + advance;
    const y = p.y + piece.offset.y;
    const tint: RGBAf32 = if (piece.colored) .{ .r = 1, .g = 1, .b = 1, .a = color.a } else color;
    _ = try self.img(arena, .fromPosSize(.{ .x = x, .y = y }, size), piece.subrect, texture, tint, 0, 0, 0);
}
