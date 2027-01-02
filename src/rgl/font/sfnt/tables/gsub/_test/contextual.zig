//! Tests: the contextual alternates of a small font made here and of Commit
//! Mono (`-Dtest-fonts`), as HarfBuzz 14.5.1 shapes them (`hb-shape
//! --script=latn --features=-liga`); plans of no lookups; tables cut short.

const std = @import("std");
const rstd = @import("rstd");
const test_fonts = @import("rstd_test_fonts");
const Plan = rstd.rgl.font.sfnt.tables.GsubTable.Plan;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const calt_font = @import("../../../../_test/calt_font.zig");
const emoji_font = @import("../../../../_test/emoji_font.zig");
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

const testing = std.testing;
const G = calt_font.G;
const calt = [_][4]u8{"calt".*};

/// `text`'s glyphs in `sfnt` after `plan`, the caller's.
fn shape(sfnt: *const Sfnt, plan: *const Plan, text: []const u8) ![]GlyphIndex {
    var out: std.ArrayList(GlyphIndex) = .empty;
    errdefer out.deinit(testing.allocator);
    var it = (try std.unicode.Utf8View.init(text)).iterator();
    while (it.nextCodepoint()) |cp| try out.append(testing.allocator, sfnt.getGlyphIndex(cp) orelse .notdef);
    const clusters = try testing.allocator.alloc(u32, out.items.len);
    defer testing.allocator.free(clusters);
    var buf: Plan.Buffer = .init(out.items, clusters, out.items.len);
    plan.apply(&buf);
    out.shrinkRetainingCapacity(buf.glyphs.len);
    return out.toOwnedSlice(testing.allocator);
}

fn expectShaped(sfnt: *const Sfnt, plan: *const Plan, text: []const u8, want: []const u16) !void {
    const got = try shape(sfnt, plan, text);
    defer testing.allocator.free(got);
    const ids = try testing.allocator.alloc(u16, got.len);
    defer testing.allocator.free(ids);
    for (ids, got) |*i, g| i.* = @backingInt(g);
    testing.expectEqualSlices(u16, want, ids) catch |err| {
        std.debug.print("text: {s}\n", .{text});
        return err;
    };
}

fn glyphs(comptime gs: []const G) [gs.len]u16 {
    var out: [gs.len]u16 = undefined;
    for (&out, gs) |*o, g| o.* = @backingInt(g);
    return out;
}

test "calt: single substitutions and chained contexts of the three formats" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    var plan: Plan = try .init(testing.allocator, sfnt.gsub orelse return error.TestUnexpectedResult, &calt);
    defer plan.deinit(testing.allocator);
    const cases = .{
        // a context sees what the lookup before replaced
        .{ "mqj,", glyphs(&.{ .m_left, .q_left, .j_right, .comma }) },
        .{ "aqua", glyphs(&.{ .a_left, .q, .notdef, .a }) },
        // a rule that replaces nothing stops the rules after it
        .{ "a(", glyphs(&.{ .a, .paren }) },
        // format 1, past its input of two
        .{ ",xxx", glyphs(&.{ .comma, .x, .x_alt, .x }) },
        // format 2, its lookahead of any glyph
        .{ "a ia", glyphs(&.{ .a, .space, .i_right, .a }) },
        .{ "a i", glyphs(&.{ .a, .space, .i }) },
        .{ "zz", glyphs(&.{ .z_alt, .z_alt }) },
        .{ "qqq", glyphs(&.{ .q_left, .q_left, .q }) },
        .{ "mai", glyphs(&.{ .m, .a_left, .i_right }) },
        // the default script's second calt is not Latin's
        .{ "maa", glyphs(&.{ .m, .a, .a }) },
        .{ "qa", glyphs(&.{ .q, .a }) },
        .{ "mia", glyphs(&.{ .m_left, .i_right, .a }) },
        .{ "m q,xx zj ia", glyphs(&.{ .m, .space, .q, .comma, .x, .x_alt, .space, .z_alt, .j, .space, .i_right, .a }) },
        .{ "(mqj, aqua", glyphs(&.{ .paren, .m_left, .q_left, .j_right, .comma, .space, .a_left, .q, .notdef, .a }) },
    };
    inline for (cases) |c| try expectShaped(&sfnt, &plan, c[0], &c[1]);
    try testing.expectEqual(5, plan.lookups.len);
}

test "calt: no lookups for features a table lacks, and ligatures kept" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const gsub = sfnt.gsub orelse return error.TestUnexpectedResult;
    var none: Plan = try .init(testing.allocator, gsub, &calt);
    defer none.deinit(testing.allocator);
    try testing.expectEqual(0, none.lookups.len);
    // its ccmp has one lookup, of ligatures
    var ligatures: Plan = try .init(testing.allocator, gsub, &.{"ccmp".*});
    defer ligatures.deinit(testing.allocator);
    try testing.expectEqual(1, ligatures.lookups.len);
}

test "calt: a table cut short or wrong substitutes what it can and does not crash" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const whole = (sfnt.gsub orelse return error.TestUnexpectedResult).table.data;
    const end = std.mem.trimEnd(u8, whole, "\x00").len;
    var random: std.Random.DefaultPrng = .init(1);
    const text = glyphs(&.{ .paren, .m, .q, .j, .comma, .x, .x, .space, .i, .a, .z, .hyphen, .greater, .a, .equal, .equal, .equal });
    for (0..end) |n| {
        for (0..2) |wrong| {
            const copy = try testing.allocator.dupe(u8, whole[0..if (wrong == 0) n else end]);
            defer testing.allocator.free(copy);
            if (wrong == 1) copy[n] = random.random().int(u8);
            var plan: Plan = try .init(testing.allocator, .{ .table = .{ .data = copy } }, &.{ "calt".*, "liga".*, "cv01".*, "ss02".* });
            defer plan.deinit(testing.allocator);
            var gs: [text.len]GlyphIndex = undefined;
            for (&gs, text) |*g, t| g.* = @fromBackingInt(t);
            var clusters: [text.len]u32 = undefined;
            var buf: Plan.Buffer = .init(&gs, &clusters, text.len);
            plan.apply(&buf);
        }
    }
}

test "calt: Commit Mono's smart kerning" {
    const data = test_fonts.commit_mono orelse return error.SkipZigTest;
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    var plan: Plan = try .init(testing.allocator, sfnt.gsub orelse return error.TestUnexpectedResult, &calt);
    defer plan.deinit(testing.allocator);
    // CommitMonoNerdFontMono-Regular.otf of Nerd Fonts 3.5.1
    try expectShaped(&sfnt, &plan, "Mq/", &.{ 11861, 12364, 19 });
    try expectShaped(&sfnt, &plan, "aqua", &.{ 11964, 85, 89, 11967 });
    try expectShaped(&sfnt, &plan, "(mqj,", &.{ 12, 12309, 12364, 12264, 16 });
    try expectShaped(&sfnt, &plan, "equip", &.{ 12093, 85, 12445, 77, 84 });
    try expectShaped(&sfnt, &plan, "wq_l", &.{ 12468, 12364, 67, 80 });
    try expectShaped(&sfnt, &plan, "if (x) return y;", &.{ 77, 74, 4, 12, 92, 13, 4, 12388, 73, 88, 89, 86, 82, 4, 93, 31 });
    try expectShaped(&sfnt, &plan, "Mq/ (mqj, aqua equip wq_l", &.{ 11861, 12364, 19, 4, 12, 12309, 12364, 12264, 16, 4, 11964, 85, 89, 11967, 4, 12093, 85, 12445, 77, 84, 4, 12468, 12364, 67, 80 });
}
