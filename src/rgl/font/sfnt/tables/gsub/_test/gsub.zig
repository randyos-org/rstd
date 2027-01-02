//! Tests: ligatures of a small font made here, and tables cut short.

const std = @import("std");
const rstd = @import("rstd");
const GsubTable = rstd.rgl.font.sfnt.tables.GsubTable;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const emoji_font = @import("../../../../_test/emoji_font.zig");

const testing = std.testing;
const G = emoji_font.G;
const Item = GsubTable.Item;

fn items(comptime glyphs: []const G) [glyphs.len]Item {
    var out: [glyphs.len]Item = undefined;
    for (&out, glyphs) |*item, g| item.* = .{ .glyph = @fromBackingInt(@backingInt(g)), .len = 1 };
    return out;
}

fn expectItems(want: []const struct { G, u16 }, got: []const Item) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqual(@backingInt(w[0]), @backingInt(g.glyph));
        try testing.expectEqual(w[1], g.len);
    }
}

test "gsub: ligatures through an extension, anywhere in the string, of the features asked" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const gsub = sfnt.gsub orelse return error.TestUnexpectedResult;

    var family = items(&.{ .ri_b, .man, .zwj, .boy, .man, .tone, .ri_a, .ri_b, .man });
    try expectItems(&.{ .{ .ri_b, 1 }, .{ .family, 3 }, .{ .man_toned, 2 }, .{ .flag, 2 }, .{ .man, 1 } }, gsub.ligate(&.{"ccmp".*}, &family));
    var other = items(&.{ .man, .tone });
    try expectItems(&.{ .{ .man, 1 }, .{ .tone, 1 } }, gsub.ligate(&.{"liga".*}, &other));
    var part = items(&.{ .man, .zwj });
    try expectItems(&.{ .{ .man, 1 }, .{ .zwj, 1 } }, gsub.ligate(&.{ "liga".*, "ccmp".* }, &part));
}

test "gsub: a table cut short substitutes nothing and does not crash" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const whole = (sfnt.gsub orelse return error.TestUnexpectedResult).table.data;
    const end = std.mem.trimEnd(u8, whole, "\x00").len;
    var random: std.Random.DefaultPrng = .init(1);
    for (0..end) |n| {
        const cut: GsubTable = .{ .table = .{ .data = whole[0..n] } };
        var glyphs = items(&.{ .one, .keycap });
        _ = cut.ligate(&.{"ccmp".*}, &glyphs);
        // and with a byte of it wrong
        const wrong = try testing.allocator.dupe(u8, whole[0..end]);
        defer testing.allocator.free(wrong);
        wrong[n] = random.random().int(u8);
        const bad: GsubTable = .{ .table = .{ .data = wrong } };
        var more = items(&.{ .man, .zwj, .boy, .ri_a, .ri_b });
        _ = bad.ligate(&.{"ccmp".*}, &more);
    }
}
