//! A small emoji font for the tests: glyphs of one square, drawn in colors
//! by `COLR`, and `GSUB` ligatures for sequences of them. Units per em
//! 1000, each glyph's square from the baseline up, a full em wide.

const std = @import("std");
const bytes = @import("../../../bytes.zig");
const write = @import("../sfnt/write/__root__.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

const square = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = 1000, .y = 0 }, .{ .x = 1000, .y = 1000 }, .{ .x = 0, .y = 1000 } };
const half = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = 500, .y = 0 }, .{ .x = 500, .y = 1000 }, .{ .x = 0, .y = 1000 } };

/// The glyphs, by their index.
pub const G = enum(u16) { notdef, square, half, grin, man, boy, zwj, tone, ri_a, ri_b, one, keycap, family, man_toned, flag, one_keycap, plain, blended, _ };

fn glyph(name: []const u8, contours: []const []const write.Point, codepoints: []const u21) write.Glyph {
    return .{ .name = name, .advance = 1000, .contours = contours, .codepoints = codepoints };
}

const glyphs = [_]write.Glyph{
    glyph(".notdef", &.{&square}, &.{}),
    glyph("square", &.{&square}, &.{}),
    glyph("half", &.{&half}, &.{}),
    glyph("grin", &.{}, &.{0x1F600}),
    glyph("man", &.{}, &.{0x1F468}),
    // and a heart, text unless asked for as an emoji
    glyph("boy", &.{}, &.{ 0x1F466, 0x2764 }),
    glyph("zwj", &.{}, &.{0x200D}),
    // and a card's heart, text with an outline as well as its colors
    glyph("tone", &.{&half}, &.{ 0x1F3FD, 0x2665 }),
    glyph("ri_a", &.{}, &.{0x1F1E6}),
    glyph("ri_b", &.{}, &.{0x1F1E7}),
    glyph("one", &.{&half}, &.{'1'}),
    glyph("keycap", &.{}, &.{0x20E3}),
    glyph("family", &.{}, &.{}),
    glyph("man_toned", &.{}, &.{}),
    glyph("flag", &.{}, &.{}),
    glyph("one_keycap", &.{}, &.{}),
    // not in colors; also a check mark, an emoji only when asked for
    glyph("plain", &.{&square}, &.{0x2714}),
    glyph("blended", &.{}, &.{0x1F9E9}),
};

/// The palette, red, green, blue, alpha.
pub const colors = [_][4]u8{ .{ 255, 0, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 255, 0, 255, 128 } };

/// The glyphs drawn as the square in one color, and that color.
pub const solids = [_]struct { G, u16 }{ .{ .man, 0 }, .{ .boy, 1 }, .{ .tone, 3 }, .{ .ri_a, 0 }, .{ .ri_b, 2 }, .{ .family, 2 }, .{ .man_toned, 1 }, .{ .flag, 3 }, .{ .one_keycap, 4 } };

const ligatures = [_]struct { from: []const G, to: G }{
    .{ .from = &.{ .man, .zwj, .boy }, .to = .family },
    .{ .from = &.{ .man, .tone }, .to = .man_toned },
    .{ .from = &.{ .ri_a, .ri_b }, .to = .flag },
    .{ .from = &.{ .one, .keycap }, .to = .one_keycap },
};

/// The font's bytes, the caller's.
pub fn build(gpa: Allocator) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plain = try write.write(arena, .{
        .names = .{ .family = "Test Emoji", .unique = "Test Emoji:1.0", .full = "Test Emoji", .version = "Version 1.0", .postscript = "TestEmoji" },
        .ascent = 1000,
        .descent = 0,
        .glyphs = &glyphs,
    });
    return withTables(gpa, plain, &.{
        .{ .tag = "COLR", .data = try colr(arena) },
        .{ .tag = "CPAL", .data = try cpal(arena) },
        .{ .tag = "GSUB", .data = try gsub(arena) },
    });
}

pub const Table = struct { tag: *const [4]u8, data: []const u8 };

/// `font` with `more` tables, unsorted and without checksums, which the
/// reader does not mind; the caller's.
pub fn withTables(gpa: Allocator, font: []const u8, more: []const Table) ![]u8 {
    var out: List = .empty;
    errdefer out.deinit(gpa);
    const n: usize = bytes.getU16BE(font[4..]);
    const shift = 16 * more.len;
    try out.appendSlice(gpa, font[0..4]);
    try bytes.appendIntBE(gpa, &out, u16, n + more.len);
    try out.appendSlice(gpa, font[6 .. 12 + 16 * n]);
    for (0..n) |i| {
        const at = 12 + 16 * i + 8;
        bytes.setU32BE(out.items[at..], @intCast(bytes.getU32BE(out.items[at..]) + shift));
    }
    var offset = font.len + shift;
    for (more) |t| {
        try out.appendSlice(gpa, t.tag);
        try bytes.appendIntBE(gpa, &out, u32, 0);
        try bytes.appendIntBE(gpa, &out, u32, offset);
        try bytes.appendIntBE(gpa, &out, u32, t.data.len);
        offset += t.data.len;
    }
    try out.appendSlice(gpa, font[12 + 16 * n ..]);
    for (more) |t| try out.appendSlice(gpa, t.data);
    return out.toOwnedSlice(gpa);
}

fn cpal(arena: Allocator) ![]const u8 {
    var out: List = .empty;
    for ([_]u16{ 0, colors.len, 1, colors.len }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    try bytes.appendIntBE(arena, &out, u32, 14);
    try bytes.appendIntBE(arena, &out, u16, 0);
    for (colors) |c| try out.appendSlice(arena, &.{ c[2], c[1], c[0], c[3] });
    return out.items;
}

/// PaintGlyph of `g` with the paint right after it.
fn paintGlyph(arena: Allocator, out: *List, g: G) !void {
    try out.append(arena, 10);
    try bytes.appendIntBE(arena, out, u24, 6);
    try bytes.appendIntBE(arena, out, u16, @backingInt(g));
}

fn paintSolid(arena: Allocator, out: *List, palette_index: u16) !void {
    try out.append(arena, 2);
    try bytes.appendIntBE(arena, out, u16, palette_index);
    try bytes.appendIntBE(arena, out, i16, 1 << 14);
}

fn colr(arena: Allocator) ![]const u8 {
    // base glyph list, sorted by glyph
    var paints: List = .empty;
    var records: std.ArrayList(struct { G, usize }) = .empty;
    // `grin`: the square in red, its left half in a gradient from green to
    // blue moved there by a transform
    try records.append(arena, .{ .grin, paints.items.len });
    try paints.appendSlice(arena, &.{ 1, 2, 0, 0, 0, 0 });
    for (solids) |s| {
        try records.append(arena, .{ s[0], paints.items.len });
        try paintGlyph(arena, &paints, .square);
        try paintSolid(arena, &paints, s[1]);
    }
    // `blended`: the square's red kept where the half is
    try records.append(arena, .{ .blended, paints.items.len });
    try paints.append(arena, 32);
    try bytes.appendIntBE(arena, &paints, u24, 8);
    try paints.append(arena, 5); // source in
    try bytes.appendIntBE(arena, &paints, u24, 8 + 11);
    try paintGlyph(arena, &paints, .square);
    try paintSolid(arena, &paints, 0);
    try paintGlyph(arena, &paints, .half);
    try paintSolid(arena, &paints, 1);
    std.mem.sort(@TypeOf(records.items[0]), records.items, {}, struct {
        fn less(_: void, a: @TypeOf(records.items[0]), b: @TypeOf(records.items[0])) bool {
            return @backingInt(a[0]) < @backingInt(b[0]);
        }
    }.less);

    var layers: List = .empty;
    try bytes.appendIntBE(arena, &layers, u32, 2);
    try bytes.appendIntBE(arena, &layers, u32, 12);
    try bytes.appendIntBE(arena, &layers, u32, 12 + 11);
    try paintGlyph(arena, &layers, .square);
    try paintSolid(arena, &layers, 0);
    try paintGlyph(arena, &layers, .half);
    // translate up by 0, 0 to a linear gradient from (0, 0) to (0, 1000)
    try layers.append(arena, 14);
    try bytes.appendIntBE(arena, &layers, u24, 8);
    for ([_]i16{ 0, 500 }) |v| try bytes.appendIntBE(arena, &layers, i16, v);
    try layers.append(arena, 4);
    try bytes.appendIntBE(arena, &layers, u24, 16);
    for ([_]i16{ 0, -500, 0, 500, 500, -500 }) |v| try bytes.appendIntBE(arena, &layers, i16, v);
    try layers.append(arena, 0);
    try bytes.appendIntBE(arena, &layers, u16, 2);
    for ([_][3]i16{ .{ 0, 1, 1 << 14 }, .{ 1 << 14, 2, 1 << 14 } }) |stop| for (stop) |v| try bytes.appendIntBE(arena, &layers, i16, v);

    var clips: List = .empty;
    try clips.append(arena, 1);
    try bytes.appendIntBE(arena, &clips, u32, 1);
    try bytes.appendIntBE(arena, &clips, u16, @backingInt(G.grin));
    try bytes.appendIntBE(arena, &clips, u16, @backingInt(G.man));
    try bytes.appendIntBE(arena, &clips, u24, 12);
    try clips.append(arena, 1);
    for ([_]i16{ 0, 0, 1000, 1000 }) |v| try bytes.appendIntBE(arena, &clips, i16, v);

    const header = 34;
    const list_head = 4 + 6 * records.items.len;
    var out: List = .empty;
    try bytes.appendIntBE(arena, &out, u16, 1);
    // one version 0 glyph, `plain` left out: `square` as two layers
    try bytes.appendIntBE(arena, &out, u16, 1);
    const v0 = header + list_head + paints.items.len + layers.items.len + clips.items.len;
    try bytes.appendIntBE(arena, &out, u32, v0);
    try bytes.appendIntBE(arena, &out, u32, v0 + 6);
    try bytes.appendIntBE(arena, &out, u16, 2);
    try bytes.appendIntBE(arena, &out, u32, header);
    try bytes.appendIntBE(arena, &out, u32, header + list_head + paints.items.len);
    try bytes.appendIntBE(arena, &out, u32, header + list_head + paints.items.len + layers.items.len);
    try bytes.appendIntBE(arena, &out, u32, 0);
    try bytes.appendIntBE(arena, &out, u32, 0);
    try bytes.appendIntBE(arena, &out, u32, records.items.len);
    for (records.items) |r| {
        try bytes.appendIntBE(arena, &out, u16, @backingInt(r[0]));
        try bytes.appendIntBE(arena, &out, u32, list_head + r[1]);
    }
    try out.appendSlice(arena, paints.items);
    try out.appendSlice(arena, layers.items);
    try out.appendSlice(arena, clips.items);
    for ([_]u16{ @backingInt(G.square), 0, 2, @backingInt(G.square), 0xFFFF, @backingInt(G.half), 2 }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    return out.items;
}

fn gsub(arena: Allocator) ![]const u8 {
    // one ligature subtable: coverage, then a set for each first glyph
    var firsts: std.ArrayList(u16) = .empty;
    for (ligatures) |l| {
        const f = @backingInt(l.from[0]);
        if (std.mem.findScalar(u16, firsts.items, f) == null) try firsts.append(arena, f);
    }
    std.mem.sort(u16, firsts.items, {}, std.sort.asc(u16));
    var sets: List = .empty;
    var set_offsets: std.ArrayList(usize) = .empty;
    const sub_head = 6 + 2 * firsts.items.len;
    const coverage_len = 4 + 2 * firsts.items.len;
    for (firsts.items) |f| {
        try set_offsets.append(arena, sub_head + coverage_len + sets.items.len);
        var n: usize = 0;
        for (ligatures) |l| n += @intFromBool(@backingInt(l.from[0]) == f);
        try bytes.appendIntBE(arena, &sets, u16, n);
        var at = 2 + 2 * n;
        for (ligatures) |l| if (@backingInt(l.from[0]) == f) {
            try bytes.appendIntBE(arena, &sets, u16, at);
            at += 4 + 2 * (l.from.len - 1);
        };
        for (ligatures) |l| if (@backingInt(l.from[0]) == f) {
            try bytes.appendIntBE(arena, &sets, u16, @backingInt(l.to));
            try bytes.appendIntBE(arena, &sets, u16, l.from.len);
            for (l.from[1..]) |g| try bytes.appendIntBE(arena, &sets, u16, @backingInt(g));
        };
    }
    var out: List = .empty;
    // header: no scripts, the feature list, the lookup list
    for ([_]u16{ 1, 0, 0, 10, 24 }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    try bytes.appendIntBE(arena, &out, u16, 1);
    try out.appendSlice(arena, "ccmp");
    for ([_]u16{ 8, 0, 1, 0 }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    // one lookup, an extension of the ligature subtable
    for ([_]u16{ 1, 4, 7, 0, 1, 8 }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    for ([_]u16{ 1, 4, 0, 8 }) |v| try bytes.appendIntBE(arena, &out, u16, v);
    try bytes.appendIntBE(arena, &out, u16, 1);
    try bytes.appendIntBE(arena, &out, u16, sub_head);
    try bytes.appendIntBE(arena, &out, u16, firsts.items.len);
    for (set_offsets.items) |o| try bytes.appendIntBE(arena, &out, u16, o);
    try bytes.appendIntBE(arena, &out, u16, 1);
    try bytes.appendIntBE(arena, &out, u16, firsts.items.len);
    for (firsts.items) |f| try bytes.appendIntBE(arena, &out, u16, f);
    try out.appendSlice(arena, sets.items);
    return out.items;
}
