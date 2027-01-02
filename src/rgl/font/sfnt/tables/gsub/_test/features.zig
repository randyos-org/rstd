//! Tests: features other than contextual alternates in a small font made
//! here, ligatures among them, as HarfBuzz 14.5.1 shapes them (`hb-shape
//! --script=latn` with HarfBuzz's own features off and these on), each
//! glyph with its cluster.

const std = @import("std");
const rstd = @import("rstd");
const Plan = rstd.rgl.font.sfnt.tables.GsubTable.Plan;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const calt_font = @import("../../../../_test/calt_font.zig");
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

const testing = std.testing;
const G = calt_font.G;

const Shaped = struct { G, u32 };

fn expectShaped(sfnt: *const Sfnt, tags: []const [4]u8, text: []const u8, want: []const Shaped) !void {
    const gpa = testing.allocator;
    var plan: Plan = try .init(gpa, sfnt.gsub orelse return error.TestUnexpectedResult, tags);
    defer plan.deinit(gpa);
    var gs: std.ArrayList(GlyphIndex) = .empty;
    defer gs.deinit(gpa);
    var it = (try std.unicode.Utf8View.init(text)).iterator();
    while (it.nextCodepoint()) |cp| try gs.append(gpa, sfnt.getGlyphIndex(cp) orelse .notdef);
    const n = gs.items.len;
    try gs.appendNTimes(gpa, .notdef, n + 32);
    const clusters = try gpa.alloc(u32, gs.items.len);
    defer gpa.free(clusters);
    var buf: Plan.Buffer = .init(gs.items, clusters, n);
    plan.apply(&buf);
    const got = try gpa.alloc(Shaped, buf.glyphs.len);
    defer gpa.free(got);
    for (got, buf.glyphs, buf.clusters) |*s, g, c| s.* = .{ @fromBackingInt(@intCast(@backingInt(g))), c };
    testing.expectEqualSlices(Shaped, want, got) catch |err| {
        std.debug.print("text: {s}\n", .{text});
        return err;
    };
}

test "gsub features: ligatures, alternates, a context that ligates, and a ligature split again" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const liga = [_][4]u8{"liga".*};
    const cv01 = [_][4]u8{"cv01".*};
    const ss02 = [_][4]u8{"ss02".*};
    try expectShaped(&sfnt, &liga, "a->b", &.{ .{ .a, 0 }, .{ .arrow, 1 }, .{ .notdef, 3 } });
    // the longer ligature first, then what is left
    try expectShaped(&sfnt, &liga, "====", &.{ .{ .equal_3, 0 }, .{ .equal, 3 } });
    try expectShaped(&sfnt, &liga, "= ==", &.{ .{ .equal, 0 }, .{ .space, 1 }, .{ .equal_2, 2 } });
    try expectShaped(&sfnt, &liga, "-->a", &.{ .{ .hyphen, 0 }, .{ .arrow, 1 }, .{ .a, 3 } });
    try expectShaped(&sfnt, &liga, "-", &.{.{ .hyphen, 0 }});
    // the first alternate
    try expectShaped(&sfnt, &cv01, "am", &.{ .{ .a_right, 0 }, .{ .m_left, 1 } });
    // a context's second record counts in the input the ligature left
    try expectShaped(&sfnt, &ss02, "->a", &.{ .{ .arrow, 0 }, .{ .a_left, 2 } });
    try expectShaped(&sfnt, &ss02, "-->a", &.{ .{ .hyphen, 0 }, .{ .arrow, 1 }, .{ .a_left, 3 } });
    // liga's lookup comes first in the list, and the context finds no -> after it
    try expectShaped(&sfnt, &.{ "ss02".*, "liga".* }, "->a", &.{ .{ .arrow, 0 }, .{ .a, 2 } });
    // a ligature split again: the glyphs share the first one's cluster
    try expectShaped(&sfnt, &.{"ss03".*}, "a==b", &.{ .{ .a, 0 }, .{ .equal_2, 1 }, .{ .space, 1 }, .{ .notdef, 3 } });
    try expectShaped(&sfnt, &.{"ss03".*}, "===", &.{.{ .equal_3, 0 }});
    try expectShaped(&sfnt, &.{ "ss03".*, "calt".* }, "mqj, ->a == aqua", &.{
        .{ .m_left, 0 },  .{ .q_left, 1 }, .{ .j_right, 2 }, .{ .comma, 3 },   .{ .space, 4 }, .{ .arrow, 5 },   .{ .a, 7 },  .{ .space, 8 },
        .{ .equal_2, 9 }, .{ .space, 9 },  .{ .space, 11 },  .{ .a_left, 12 }, .{ .q, 13 },    .{ .notdef, 14 }, .{ .a, 15 },
    });
    const line = "mqj, ->a === aqua";
    try expectShaped(&sfnt, &.{ "liga".*, "calt".* }, line, &.{
        .{ .m_left, 0 },  .{ .q_left, 1 }, .{ .j_right, 2 }, .{ .comma, 3 }, .{ .space, 4 },   .{ .arrow, 5 }, .{ .a, 7 }, .{ .space, 8 },
        .{ .equal_3, 9 }, .{ .space, 12 }, .{ .a_left, 13 }, .{ .q, 14 },    .{ .notdef, 15 }, .{ .a, 16 },
    });
    try expectShaped(&sfnt, &.{ "cv01".*, "calt".* }, line, &.{
        .{ .m_left, 0 }, .{ .q_left, 1 }, .{ .j_right, 2 }, .{ .comma, 3 },  .{ .space, 4 },   .{ .hyphen, 5 }, .{ .greater, 6 }, .{ .a_right, 7 },  .{ .space, 8 },
        .{ .equal, 9 },  .{ .equal, 10 }, .{ .equal, 11 },  .{ .space, 12 }, .{ .a_left, 13 }, .{ .q, 14 },     .{ .notdef, 15 }, .{ .a_right, 16 },
    });
    try expectShaped(&sfnt, &ss02, line, &.{
        .{ .m, 0 },     .{ .q, 1 },      .{ .j, 2 },      .{ .comma, 3 },  .{ .space, 4 }, .{ .arrow, 5 }, .{ .a_left, 7 },  .{ .space, 8 },
        .{ .equal, 9 }, .{ .equal, 10 }, .{ .equal, 11 }, .{ .space, 12 }, .{ .a, 13 },    .{ .q, 14 },    .{ .notdef, 15 }, .{ .a, 16 },
    });
}
