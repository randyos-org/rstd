//! The `cmap` table: format 4 for the Basic Multilingual Plane and format 12
//! for every code point, as svg2ttf writes them (fontello/svg2ttf
//! `lib/ttf/tables/cmap.js`, MIT, Copyright (C) 2013-2015 by Vitaly Puzrin),
//! under Unicode (platform 0) and Windows (platform 3).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

/// A code point and its glyph.
pub const Entry = struct { codepoint: u21, glyph: u16 };

/// The code points of `glyphs`, sorted, each mapped once.
pub fn entries(gpa: Allocator, glyphs: []const types.Glyph) types.Error![]Entry {
    var list: std.ArrayList(Entry) = .empty;
    errdefer list.deinit(gpa);
    for (glyphs, 0..) |g, i| for (g.codepoints) |cp| {
        if (i == 0) return error.MissingGlyphMapped;
        if (cp == 0xFFFF or cp == 0xFFFE or (cp >= 0xD800 and cp <= 0xDFFF) or cp > 0x10FFFF) return error.CodepointInvalid;
        try list.append(gpa, .{ .codepoint = cp, .glyph = @intCast(i) });
    };
    std.mem.sort(Entry, list.items, {}, lessThan);
    if (list.items.len > 1) for (list.items[1..], list.items[0 .. list.items.len - 1]) |e, prev| {
        if (e.codepoint == prev.codepoint) return error.CodepointTwice;
    };
    return list.toOwnedSlice(gpa);
}

fn lessThan(_: void, a: Entry, b: Entry) bool {
    return a.codepoint < b.codepoint;
}

/// The table, for `map` sorted by code point.
pub fn build(gpa: Allocator, map: []const Entry) types.Error!List {
    var fmt4 = try format4(gpa, map);
    defer fmt4.deinit(gpa);
    var fmt12 = try format12(gpa, map);
    defer fmt12.deinit(gpa);
    const records = [_]struct { platform: u16, encoding: u16, twelve: bool }{
        .{ .platform = 0, .encoding = 3, .twelve = false },
        .{ .platform = 0, .encoding = 4, .twelve = true },
        .{ .platform = 3, .encoding = 1, .twelve = false },
        .{ .platform = 3, .encoding = 10, .twelve = true },
    };
    const off4: u32 = 4 + 8 * records.len;
    const off12: u32 = off4 + @as(u32, @intCast(fmt4.items.len));
    var out: List = .empty;
    errdefer out.deinit(gpa);
    try bytes.appendIntBE(gpa, &out, u16, 0); // version
    try bytes.appendIntBE(gpa, &out, u16, records.len);
    for (records) |r| {
        try bytes.appendIntBE(gpa, &out, u16, r.platform);
        try bytes.appendIntBE(gpa, &out, u16, r.encoding);
        try bytes.appendIntBE(gpa, &out, u32, if (r.twelve) off12 else off4);
    }
    try out.appendSlice(gpa, fmt4.items);
    try out.appendSlice(gpa, fmt12.items);
    return out;
}

/// Segments of consecutive code points below U+FFFF, each through the
/// glyph index array, then the closing U+FFFF segment.
fn format4(gpa: Allocator, map: []const Entry) types.Error!List {
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(gpa);
    var bmp: usize = 0;
    for (map, 0..) |e, i| {
        if (e.codepoint >= 0xFFFF) break;
        if (i == 0 or e.codepoint != map[i - 1].codepoint + 1) try starts.append(gpa, i);
        bmp = i + 1;
    }
    try starts.append(gpa, bmp);
    const segments = starts.items.len - 1;
    const seg_count = segments + 1;
    const length = 16 + 8 * seg_count + 2 * bmp;
    if (length > std.math.maxInt(u16)) return error.TableTooLarge;
    var out: List = .empty;
    errdefer out.deinit(gpa);
    try bytes.appendIntBE(gpa, &out, u16, 4);
    try bytes.appendIntBE(gpa, &out, u16, length);
    try bytes.appendIntBE(gpa, &out, u16, 0); // language
    const exp = std.math.log2_int(usize, seg_count);
    const search_range = @as(usize, 2) << exp;
    try bytes.appendIntBE(gpa, &out, u16, 2 * seg_count);
    try bytes.appendIntBE(gpa, &out, u16, search_range);
    try bytes.appendIntBE(gpa, &out, u16, exp);
    try bytes.appendIntBE(gpa, &out, u16, 2 * seg_count - search_range);
    for (0..segments) |s| try bytes.appendIntBE(gpa, &out, u16, map[starts.items[s + 1] - 1].codepoint);
    try bytes.appendIntBE(gpa, &out, u16, 0xFFFF);
    try bytes.appendIntBE(gpa, &out, u16, 0); // reservedPad
    for (0..segments) |s| try bytes.appendIntBE(gpa, &out, u16, map[starts.items[s]].codepoint);
    try bytes.appendIntBE(gpa, &out, u16, 0xFFFF);
    for (0..segments) |_| try bytes.appendIntBE(gpa, &out, u16, 0);
    try bytes.appendIntBE(gpa, &out, u16, 1);
    // each segment's offset from its own idRangeOffset to its first glyph index
    for (0..segments) |s| try bytes.appendIntBE(gpa, &out, u16, 2 * (seg_count - s + starts.items[s]));
    try bytes.appendIntBE(gpa, &out, u16, 0);
    for (map[0..bmp]) |e| try bytes.appendIntBE(gpa, &out, u16, e.glyph);
    return out;
}

/// Groups of consecutive code points mapped to consecutive glyphs.
fn format12(gpa: Allocator, map: []const Entry) Allocator.Error!List {
    var groups: std.ArrayList([3]u32) = .empty;
    defer groups.deinit(gpa);
    for (map) |e| {
        if (groups.items.len > 0) {
            const last = &groups.items[groups.items.len - 1];
            if (e.codepoint == last[1] + 1 and e.glyph == last[2] + (last[1] - last[0]) + 1) {
                last[1] = e.codepoint;
                continue;
            }
        }
        try groups.append(gpa, .{ e.codepoint, e.codepoint, e.glyph });
    }
    var out: List = .empty;
    errdefer out.deinit(gpa);
    try bytes.appendIntBE(gpa, &out, u16, 12);
    try bytes.appendIntBE(gpa, &out, u16, 0); // reserved
    try bytes.appendIntBE(gpa, &out, u32, 16 + 12 * groups.items.len);
    try bytes.appendIntBE(gpa, &out, u32, 0); // language
    try bytes.appendIntBE(gpa, &out, u32, groups.items.len);
    for (groups.items) |g| for (g) |v| try bytes.appendIntBE(gpa, &out, u32, v);
    return out;
}
