//! A small monospaced font for the tests of contextual alternates: letters,
//! each a box, and their copies moved left or right, as smart kerning swaps
//! them, and a `GSUB` whose `calt` does it with single substitutions and
//! chained contexts of the three formats, one of them an extension, in an
//! order of its own; a second `calt` only the default script has, and a
//! `ss01`; and for other features, a `liga` of two and three characters
//! whose glyphs are as wide as those, a `cv01` of alternates, a `ss02` whose
//! context applies the ligatures and a lookup after them, and a `ss03`
//! that splits a ligature again.
//! What HarfBuzz 14.5.1 makes of it is in `sfnt/tables/gsub/_test`.

const std = @import("std");
const bytes = @import("../../../bytes.zig");
const write = @import("../sfnt/write/__root__.zig");
const emoji_font = @import("emoji_font.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

/// The glyphs, by their index.
pub const G = enum(u16) { notdef, space, a, a_left, a_right, m, m_left, q, q_left, q_right, j, j_right, comma, paren, i, i_right, x, x_alt, y, z, z_alt, hyphen, greater, equal, arrow, equal_2, equal_3, _ };

/// A box, and the box moved left and right, as the copies are.
const box = boxAt(100);
const left = boxAt(0);
const right = boxAt(200);

fn boxAt(x: i16) [4]write.Point {
    return .{ .{ .x = x, .y = 0 }, .{ .x = x + 400, .y = 0 }, .{ .x = x + 400, .y = 500 }, .{ .x = x, .y = 500 } };
}

fn glyph(name: []const u8, codepoints: []const u21) write.Glyph {
    const shape: []const write.Point = if (std.mem.endsWith(u8, name, ".left")) &left else if (std.mem.endsWith(u8, name, ".right")) &right else &box;
    return .{ .name = name, .advance = 600, .contours = if (codepoints.len == 1 and codepoints[0] == ' ') &.{} else &.{shape}, .codepoints = codepoints };
}

/// A ligature of `n` characters, a box across their width.
fn wideGlyph(name: []const u8, comptime n: i16) write.Glyph {
    const shape = comptime [4]write.Point{ .{ .x = 100, .y = 0 }, .{ .x = 600 * n - 100, .y = 0 }, .{ .x = 600 * n - 100, .y = 500 }, .{ .x = 100, .y = 500 } };
    return .{ .name = name, .advance = 600 * n, .contours = &.{&shape}, .codepoints = &.{} };
}

const glyphs = [_]write.Glyph{
    glyph(".notdef", &.{}),      glyph("space", &.{' '}),           glyph("a", &.{'a'}),       glyph("a.left", &.{}),       glyph("a.right", &.{}),
    glyph("m", &.{'m'}),         glyph("m.left", &.{}),             glyph("q", &.{'q'}),       glyph("q.left", &.{}),       glyph("q.right", &.{}),
    glyph("j", &.{'j'}),         glyph("j.right", &.{}),            glyph("comma", &.{','}),   glyph("parenleft", &.{'('}), glyph("i", &.{'i'}),
    glyph("i.right", &.{}),      glyph("x", &.{'x'}),               glyph("x.alt", &.{}),      glyph("y", &.{'y'}),         glyph("z", &.{'z'}),
    glyph("z.alt", &.{}),        glyph("hyphen", &.{'-'}),          glyph("greater", &.{'>'}), glyph("equal", &.{'='}),     wideGlyph("arrow", 2),
    wideGlyph("equal_equal", 2), wideGlyph("equal_equal_equal", 3),
};

/// The font's bytes, the caller's.
pub fn build(gpa: Allocator) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plain = try write.write(arena, .{
        .names = .{ .family = "Test Calt", .unique = "Test Calt:1.0", .full = "Test Calt", .version = "Version 1.0", .postscript = "TestCalt" },
        .ascent = 800,
        .descent = -200,
        .glyphs = &glyphs,
    });
    return emoji_font.withTables(gpa, plain, &.{.{ .tag = "GSUB", .data = try gsub(arena) }});
}

fn u16s(arena: Allocator, out: *List, values: []const u16) !void {
    for (values) |v| try bytes.appendIntBE(arena, out, u16, v);
}

fn ids(arena: Allocator, gs: []const G) ![]const u16 {
    const out = try arena.alloc(u16, gs.len);
    for (out, gs) |*o, g| o.* = @backingInt(g);
    return out;
}

/// Coverage format 1 of `gs`, which are in order.
fn coverage(arena: Allocator, gs: []const G) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, @intCast(gs.len) });
    try u16s(arena, &out, try ids(arena, gs));
    return out.items;
}

/// Coverage format 2 of one range.
fn coverageRange(arena: Allocator, first: G, last: G) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 2, 1, @backingInt(first), @backingInt(last), 0 });
    return out.items;
}

/// Single substitution format 2.
fn singleList(arena: Allocator, from: []const G, to: []const G) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 2, @intCast(6 + 2 * to.len), @intCast(to.len) });
    try u16s(arena, &out, try ids(arena, to));
    try out.appendSlice(arena, try coverage(arena, from));
    return out.items;
}

/// Single substitution format 1.
fn singleDelta(arena: Allocator, from: []const G, delta: i16) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, 6, @bitCast(delta) });
    try out.appendSlice(arena, try coverage(arena, from));
    return out.items;
}

const Record = struct { seq: u16, lookup: u16 };

/// Chained context format 3, each coverage a list of glyphs.
fn chainCoverages(arena: Allocator, backtrack: []const []const G, input: []const []const G, lookahead: []const []const G, records: []const Record) ![]const u8 {
    const head = 2 + 2 * (4 + backtrack.len + input.len + lookahead.len) + 4 * records.len;
    var coverages: List = .empty;
    var out: List = .empty;
    try u16s(arena, &out, &.{3});
    for ([_][]const []const G{ backtrack, input, lookahead }) |seq| {
        try u16s(arena, &out, &.{@intCast(seq.len)});
        for (seq) |c| {
            try u16s(arena, &out, &.{@intCast(head + coverages.items.len)});
            try coverages.appendSlice(arena, try coverage(arena, c));
        }
    }
    try u16s(arena, &out, &.{@intCast(records.len)});
    for (records) |r| try u16s(arena, &out, &.{ r.seq, r.lookup });
    try out.appendSlice(arena, coverages.items);
    return out.items;
}

/// A rule of chained context format 1 or 2: values are glyphs or classes,
/// the input without its first.
fn chainRule(arena: Allocator, out: *List, backtrack: []const u16, input_rest: []const u16, lookahead: []const u16, records: []const Record) !void {
    try u16s(arena, out, &.{@intCast(backtrack.len)});
    try u16s(arena, out, backtrack);
    try u16s(arena, out, &.{@intCast(input_rest.len + 1)});
    try u16s(arena, out, input_rest);
    try u16s(arena, out, &.{@intCast(lookahead.len)});
    try u16s(arena, out, lookahead);
    try u16s(arena, out, &.{@intCast(records.len)});
    for (records) |r| try u16s(arena, out, &.{ r.seq, r.lookup });
}

/// Chained context format 1, one rule set of one rule, for the glyph `first`.
fn chainGlyphs(arena: Allocator, first: G, backtrack: []const G, input_rest: []const G, lookahead: []const G, records: []const Record) ![]const u8 {
    var rule: List = .empty;
    try chainRule(arena, &rule, try ids(arena, backtrack), try ids(arena, input_rest), try ids(arena, lookahead), records);
    var out: List = .empty;
    // header, the set (a count and one offset), the rule, the coverage
    try u16s(arena, &out, &.{ 1, @intCast(8 + 4 + rule.items.len), 1, 8, 1, 4 });
    try out.appendSlice(arena, rule.items);
    try out.appendSlice(arena, try coverage(arena, &.{first}));
    return out.items;
}

/// Chained context format 2: the input's class 1 is `ones`, the
/// backtrack's class 1 `before`, no lookahead classes (all class 0); the
/// set of class 1 has one rule, that of class 0 none.
fn chainClasses(arena: Allocator, ones: G, before: G, lookahead: []const u16, records: []const Record) ![]const u8 {
    var rule: List = .empty;
    try chainRule(arena, &rule, &.{1}, &.{}, lookahead, records);
    const head = 16;
    const set = head;
    const set_len = 4 + rule.items.len;
    const input_classes = set + set_len;
    const backtrack_classes = input_classes + 8;
    const covered = backtrack_classes + 10;
    var out: List = .empty;
    try u16s(arena, &out, &.{ 2, @intCast(covered), @intCast(backtrack_classes), @intCast(input_classes), 0, 2, 0, @intCast(set) });
    try u16s(arena, &out, &.{ 1, 4 });
    try out.appendSlice(arena, rule.items);
    // format 1: one value from `ones`
    try u16s(arena, &out, &.{ 1, @backingInt(ones), 1, 1 });
    // format 2: one range
    try u16s(arena, &out, &.{ 2, 1, @backingInt(before), @backingInt(before), 1 });
    try out.appendSlice(arena, try coverage(arena, &.{ones}));
    return out.items;
}

/// An extension of `subtable` of `kind`.
fn extension(arena: Allocator, kind: u16, subtable: []const u8) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, kind });
    try bytes.appendIntBE(arena, &out, u32, 8);
    try out.appendSlice(arena, subtable);
    return out.items;
}

fn lookup(arena: Allocator, kind: u16, subtables: []const []const u8) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ kind, 0, @intCast(subtables.len) });
    var at = 6 + 2 * subtables.len;
    for (subtables) |s| {
        try u16s(arena, &out, &.{@intCast(at)});
        at += s.len;
    }
    for (subtables) |s| try out.appendSlice(arena, s);
    return out.items;
}

const wide = [_]G{ .a, .m, .q };
const narrow = [_]G{ .q, .j, .i };

fn lookups(arena: Allocator) ![]const []const u8 {
    return arena.dupe([]const u8, &.{
        // 0: to the left
        try lookup(arena, 1, &.{try singleList(arena, &.{ .a, .m, .q }, &.{ .a_left, .m_left, .q_left })}),
        // 1: to the right
        try lookup(arena, 1, &.{try singleList(arena, &.{ .a, .j, .q, .i }, &.{ .a_right, .j_right, .q_right, .i_right })}),
        // 2: x to x.alt, by a delta
        try lookup(arena, 1, &.{try singleDelta(arena, &.{.x}, 1)}),
        // 3: a wide letter before a narrow one moves left, but not before a parenthesis
        try lookup(arena, 6, &.{
            try chainCoverages(arena, &.{}, &.{&wide}, &.{&.{.paren}}, &.{}),
            try chainCoverages(arena, &.{}, &.{&wide}, &.{&narrow}, &.{.{ .seq = 0, .lookup = 0 }}),
        }),
        // 4: a narrow letter after one moved left moves right
        try lookup(arena, 6, &.{try chainCoverages(arena, &.{&.{ .a_left, .m_left, .q_left }}, &.{&.{ .j, .i, .a }}, &.{}, &.{.{ .seq = 0, .lookup = 1 }})}),
        // 5: after a comma, the second of two x, as an extension
        try lookup(arena, 7, &.{try extension(arena, 6, try chainGlyphs(arena, .x, &.{.comma}, &.{.x}, &.{}, &.{.{ .seq = 1, .lookup = 2 }}))}),
        // 6: i after a space and before anything moves right
        try lookup(arena, 6, &.{try chainClasses(arena, .i, .space, &.{0}, &.{.{ .seq = 0, .lookup = 1 }})}),
        // 7: in the default script's own calt and in ss01: every letter to the left
        try lookup(arena, 1, &.{try singleList(arena, &.{ .a, .m, .q }, &.{ .a_left, .m_left, .q_left })}),
        // 8: z to z.alt everywhere, its coverage a range
        try lookup(arena, 1, &.{try singleRange(arena)}),
        // 9: ligatures, the longer first
        try lookup(arena, 4, &.{try ligatures(arena)}),
        // 10: alternates, of which a feature on takes the first
        try lookup(arena, 3, &.{try alternates(arena, &.{ .a, .m }, &.{ &.{ .a_right, .a_left }, &.{.m_left} })}),
        // 11: -> before a: the ligature, then the a after it to the left
        try lookup(arena, 6, &.{try chainCoverages(arena, &.{}, &.{ &.{.hyphen}, &.{.greater}, &.{.a} }, &.{}, &.{ .{ .seq = 0, .lookup = 9 }, .{ .seq = 1, .lookup = 0 } })}),
        // 12: == split again, as Commit Mono's ligatures are: the ligature and a space
        try lookup(arena, 2, &.{try multiple(arena, .equal_2, &.{ .equal_2, .space })}),
    });
}

/// Ligature substitution format 1: -> and ==, ===.
fn ligatures(arena: Allocator) ![]const u8 {
    const sets = [_][]const []const G{
        &.{&.{ .arrow, .greater }},
        &.{ &.{ .equal_3, .equal, .equal }, &.{ .equal_2, .equal } },
    };
    var body: List = .empty;
    var offsets: [sets.len]u16 = undefined;
    const head = 6 + 2 * sets.len;
    for (sets, &offsets) |set, *o| {
        o.* = @intCast(head + body.items.len);
        try u16s(arena, &body, &.{@intCast(set.len)});
        var at = 2 + 2 * set.len;
        for (set) |l| {
            try u16s(arena, &body, &.{@intCast(at)});
            at += 4 + 2 * (l.len - 1);
        }
        // each: the ligature, the count of its parts, the parts after the first
        for (set) |l| {
            try u16s(arena, &body, &.{ @backingInt(l[0]), @intCast(l.len) });
            try u16s(arena, &body, try ids(arena, l[1..]));
        }
    }
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, @intCast(head + body.items.len), sets.len });
    try u16s(arena, &out, &offsets);
    try out.appendSlice(arena, body.items);
    try out.appendSlice(arena, try coverage(arena, &.{ .hyphen, .equal }));
    return out.items;
}

/// Multiple substitution format 1 of `from` to `to`.
fn multiple(arena: Allocator, from: G, to: []const G) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, @intCast(8 + 2 + 2 * to.len), 1, 8, @intCast(to.len) });
    try u16s(arena, &out, try ids(arena, to));
    try out.appendSlice(arena, try coverage(arena, &.{from}));
    return out.items;
}

/// Alternate substitution format 1 of `from`, in order, to `to`.
fn alternates(arena: Allocator, from: []const G, to: []const []const G) ![]const u8 {
    var body: List = .empty;
    var offsets: List = .empty;
    const head = 6 + 2 * from.len;
    for (to) |set| {
        try u16s(arena, &offsets, &.{@intCast(head + body.items.len)});
        try u16s(arena, &body, &.{@intCast(set.len)});
        try u16s(arena, &body, try ids(arena, set));
    }
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, @intCast(head + body.items.len), @intCast(from.len) });
    try out.appendSlice(arena, offsets.items);
    try out.appendSlice(arena, body.items);
    try out.appendSlice(arena, try coverage(arena, from));
    return out.items;
}

fn singleRange(arena: Allocator) ![]const u8 {
    var out: List = .empty;
    try u16s(arena, &out, &.{ 1, 6, 1 });
    try out.appendSlice(arena, try coverageRange(arena, .z, .z));
    return out.items;
}

const Feature = struct { tag: *const [4]u8, lookups: []const u16 };

/// The first `calt` in an order of its own; the second only the default
/// script asks for.
const features = [_]Feature{
    .{ .tag = "calt", .lookups = &.{ 8, 3, 6, 4, 5 } },
    .{ .tag = "calt", .lookups = &.{7} },
    .{ .tag = "ss01", .lookups = &.{7} },
    .{ .tag = "liga", .lookups = &.{9} },
    .{ .tag = "cv01", .lookups = &.{10} },
    .{ .tag = "ss02", .lookups = &.{11} },
    .{ .tag = "ss03", .lookups = &.{ 9, 12 } },
};

const Script = struct { tag: *const [4]u8, features: []const u16 };

const scripts = [_]Script{
    .{ .tag = "DFLT", .features = &.{ 0, 1, 2, 3, 4, 5, 6 } },
    .{ .tag = "latn", .features = &.{ 0, 2, 3, 4, 5, 6 } },
};

fn gsub(arena: Allocator) ![]const u8 {
    var script_list: List = .empty;
    try u16s(arena, &script_list, &.{@intCast(scripts.len)});
    var at = 2 + 6 * scripts.len;
    for (scripts) |s| {
        try script_list.appendSlice(arena, s.tag);
        try u16s(arena, &script_list, &.{@intCast(at)});
        at += 4 + 6 + 2 * s.features.len;
    }
    for (scripts) |s| {
        try u16s(arena, &script_list, &.{ 4, 0, 0, 0xFFFF, @intCast(s.features.len) });
        try u16s(arena, &script_list, s.features);
    }

    var feature_list: List = .empty;
    try u16s(arena, &feature_list, &.{@intCast(features.len)});
    at = 2 + 6 * features.len;
    for (features) |f| {
        try feature_list.appendSlice(arena, f.tag);
        try u16s(arena, &feature_list, &.{@intCast(at)});
        at += 4 + 2 * f.lookups.len;
    }
    for (features) |f| {
        try u16s(arena, &feature_list, &.{ 0, @intCast(f.lookups.len) });
        try u16s(arena, &feature_list, f.lookups);
    }

    const all = try lookups(arena);
    var lookup_list: List = .empty;
    try u16s(arena, &lookup_list, &.{@intCast(all.len)});
    at = 2 + 2 * all.len;
    for (all) |l| {
        try u16s(arena, &lookup_list, &.{@intCast(at)});
        at += l.len;
    }
    for (all) |l| try lookup_list.appendSlice(arena, l);

    var out: List = .empty;
    const scripts_at = 10;
    const features_at = scripts_at + script_list.items.len;
    try u16s(arena, &out, &.{ 1, 0, scripts_at, @intCast(features_at), @intCast(features_at + feature_list.items.len) });
    try out.appendSlice(arena, script_list.items);
    try out.appendSlice(arena, feature_list.items);
    try out.appendSlice(arena, lookup_list.items);
    return out.items;
}
