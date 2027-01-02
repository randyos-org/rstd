//! The tables of a font's metrics: `head`, `hhea`, `maxp`, `OS/2` (version
//! 4) and `hmtx`, with the values svg2ttf gives the fields an icon font does
//! not set (fontello/svg2ttf `lib/sfnt.js` and `lib/ttf/tables/`, MIT,
//! Copyright (C) 2013-2015 by Vitaly Puzrin).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");
const cmap = @import("cmap.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;
const Box = types.Box;

/// What the tables take from the glyphs.
pub const Summary = struct {
    font_box: Box,
    max_advance: u16,
    min_lsb: i16,
    min_rsb: i16,
    max_extent: i16,
    avg_advance: i16,
    max_points: u16,
    max_contours: u16,
};

pub fn summarize(font: types.Font, boxes: []const Box, max_points: u16, max_contours: u16) Summary {
    var s: Summary = .{ .font_box = .{}, .max_advance = 0, .min_lsb = 0, .min_rsb = 0, .max_extent = 0, .avg_advance = 0, .max_points = max_points, .max_contours = max_contours };
    var first = true;
    var sum: u64 = 0;
    var widths: u64 = 0;
    for (font.glyphs, boxes) |g, b| {
        s.max_advance = @max(s.max_advance, g.advance);
        if (g.advance > 0) {
            sum += g.advance;
            widths += 1;
        }
        if (g.contours.len == 0) continue;
        const rsb: i32 = @as(i32, g.advance) - b.x_max;
        const rsb16: i16 = @intCast(std.math.clamp(rsb, std.math.minInt(i16), std.math.maxInt(i16)));
        if (first) {
            s.font_box = b;
            s.min_lsb = b.x_min;
            s.min_rsb = rsb16;
            s.max_extent = b.x_max;
            first = false;
            continue;
        }
        s.font_box = .{ .x_min = @min(s.font_box.x_min, b.x_min), .y_min = @min(s.font_box.y_min, b.y_min), .x_max = @max(s.font_box.x_max, b.x_max), .y_max = @max(s.font_box.y_max, b.y_max) };
        s.min_lsb = @min(s.min_lsb, b.x_min);
        s.min_rsb = @min(s.min_rsb, rsb16);
        s.max_extent = @max(s.max_extent, b.x_max);
    }
    if (widths > 0) s.avg_advance = @intCast(@min(sum / widths, std.math.maxInt(i16)));
    return s;
}

/// `head`, its checkSumAdjustment zero (set once the font is assembled).
pub fn head(gpa: Allocator, font: types.Font, s: Summary) Allocator.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const w = Writer{ .gpa = gpa, .out = &out };
    try w.u32_(0x00010000);
    try w.u32_(font.revision);
    try w.u32_(0); // checkSumAdjustment
    try w.u32_(0x5F0F3CF5);
    try w.u16_(0x000B); // baseline and left side bearing at 0, integer ppem
    try w.u16_(font.units_per_em);
    try w.i64_(font.date);
    try w.i64_(font.date);
    try w.box(s.font_box);
    try w.u16_(0); // macStyle
    try w.u16_(8); // lowestRecPPEM
    try w.i16_(2); // fontDirectionHint
    try w.i16_(1); // indexToLocFormat: long
    try w.i16_(0); // glyphDataFormat
    return out;
}

pub fn hhea(gpa: Allocator, font: types.Font, s: Summary) Allocator.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const w = Writer{ .gpa = gpa, .out = &out };
    try w.u32_(0x00010000);
    try w.i16_(font.ascent);
    try w.i16_(font.descent);
    try w.i16_(font.line_gap);
    try w.u16_(s.max_advance);
    try w.i16_(s.min_lsb);
    try w.i16_(s.min_rsb);
    try w.i16_(s.max_extent);
    try w.i16_(1); // caretSlopeRise
    try w.i16_(0); // caretSlopeRun
    for (0..5) |_| try w.i16_(0); // caretOffset, reserved
    try w.i16_(0); // metricDataFormat
    try w.u16_(@intCast(font.glyphs.len));
    return out;
}

/// `maxp` version 1.0, for glyphs without instructions.
pub fn maxp(gpa: Allocator, font: types.Font, s: Summary) Allocator.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const w = Writer{ .gpa = gpa, .out = &out };
    try w.u32_(0x00010000);
    try w.u16_(@intCast(font.glyphs.len));
    try w.u16_(s.max_points);
    try w.u16_(s.max_contours);
    try w.u16_(0); // maxCompositePoints
    try w.u16_(0); // maxCompositeContours
    try w.u16_(2); // maxZones
    for (0..8) |_| try w.u16_(0); // twilight points to component depth
    return out;
}

pub fn os2(gpa: Allocator, font: types.Font, s: Summary, map: []const cmap.Entry) Allocator.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const w = Writer{ .gpa = gpa, .out = &out };
    const height: i32 = @as(i32, font.ascent) - font.descent;
    const em: i32 = font.units_per_em;
    try w.u16_(4);
    try w.i16_(s.avg_advance);
    try w.u16_(font.weight_class);
    try w.u16_(5); // usWidthClass: medium
    try w.u16_(0); // fsType: installable
    // sub- and superscripts, strikeout: svg2ttf's proportions
    try w.i16_(scaled(em, 0.6347));
    try w.i16_(scaled(height, 0.7));
    try w.i16_(0);
    try w.i16_(scaled(height, 0.14));
    try w.i16_(scaled(em, 0.6347));
    try w.i16_(scaled(height, 0.7));
    try w.i16_(0);
    try w.i16_(scaled(height, 0.48));
    try w.i16_(scaled(height, 0.049));
    try w.i16_(scaled(height, 0.258));
    try w.i16_(0); // sFamilyClass
    try out.appendNTimes(gpa, 0, 10); // panose: any
    var range2: u32 = 0;
    for (map) |e| {
        if (e.codepoint >= 0xE000 and e.codepoint <= 0xF8FF) range2 |= 1 << (60 - 32); // Private Use Area
        if (e.codepoint > 0xFFFF) range2 |= 1 << (57 - 32); // Non-Plane 0
    }
    try w.u32_(0);
    try w.u32_(range2);
    try w.u32_(0);
    try w.u32_(0);
    try out.appendSlice(gpa, &font.vendor);
    try w.u16_(0x40 | 0x80); // fsSelection: regular, use typo metrics
    const first: u32 = if (map.len > 0) map[0].codepoint else 0;
    const last: u32 = if (map.len > 0) map[map.len - 1].codepoint else 0;
    try w.u16_(@intCast(@min(first, 0xFFFF)));
    try w.u16_(@intCast(@min(last, 0xFFFF)));
    try w.i16_(font.ascent);
    try w.i16_(font.descent);
    try w.i16_(font.line_gap);
    try w.u16_(@intCast(std.math.clamp(@max(@as(i32, s.font_box.y_max), @as(i32, font.ascent) + font.line_gap), 0, 0xFFFF)));
    try w.u16_(@intCast(std.math.clamp(-@min(@as(i32, s.font_box.y_min), font.descent), 0, 0xFFFF)));
    try w.u32_(1); // ulCodePageRange1: Latin 1
    try w.u32_(0);
    try w.i16_(0); // sxHeight
    try w.i16_(0); // sCapHeight
    try w.u16_(0); // usDefaultChar: glyph 0
    try w.u16_(0); // usBreakChar: icon fonts need not have a space
    try w.u16_(0); // usMaxContext: no GSUB
    return out;
}

pub fn hmtx(gpa: Allocator, font: types.Font, boxes: []const Box) Allocator.Error!List {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const w = Writer{ .gpa = gpa, .out = &out };
    for (font.glyphs, boxes) |g, b| {
        try w.u16_(g.advance);
        try w.i16_(b.x_min);
    }
    return out;
}

fn scaled(v: i32, f: f64) i16 {
    return @intFromFloat(std.math.clamp(@trunc(@as(f64, @floatFromInt(v)) * f), -32768, 32767));
}

const Writer = struct {
    gpa: Allocator,
    out: *List,

    fn u16_(w: Writer, v: u16) Allocator.Error!void {
        try bytes.appendIntBE(w.gpa, w.out, u16, v);
    }
    fn i16_(w: Writer, v: i16) Allocator.Error!void {
        try bytes.appendIntBE(w.gpa, w.out, i16, v);
    }
    fn u32_(w: Writer, v: u32) Allocator.Error!void {
        try bytes.appendIntBE(w.gpa, w.out, u32, v);
    }
    fn i64_(w: Writer, v: i64) Allocator.Error!void {
        try bytes.appendIntBE(w.gpa, w.out, i64, v);
    }
    fn box(w: Writer, b: Box) Allocator.Error!void {
        try w.i16_(b.x_min);
        try w.i16_(b.y_min);
        try w.i16_(b.x_max);
        try w.i16_(b.y_max);
    }
};
