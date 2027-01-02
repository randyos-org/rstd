const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const unusual = text.unusual;
const Mark = unusual.Mark;

fn marks(line: []const u8) ![]Mark {
    var out: std.ArrayList(Mark) = .empty;
    errdefer out.deinit(testing.allocator);
    try unusual.find(testing.allocator, line, &out);
    return out.toOwnedSlice(testing.allocator);
}

test "text: invisible, invalid and other characters outside ASCII" {
    // a no-break space, a zero-width space, an e with an accent, two bad bytes, a control
    const got = try marks("a\u{a0}b\u{200b}c\u{e9}\xff\xfe\x01\td");
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(Mark, &.{
        .{ .min = 1, .max = 3, .kind = .invisible },
        .{ .min = 4, .max = 7, .kind = .invisible },
        .{ .min = 8, .max = 10, .kind = .other },
        .{ .min = 10, .max = 12, .kind = .invalid },
        .{ .min = 12, .max = 13, .kind = .invisible },
    }, got);
    const plain = try marks("plain\ttext");
    defer testing.allocator.free(plain);
    try testing.expectEqual(@as(usize, 0), plain.len);
    // a byte order mark, and a sequence cut at the end
    const cut = try marks("\u{feff}x\xe2\x82");
    defer testing.allocator.free(cut);
    try testing.expectEqualSlices(Mark, &.{
        .{ .min = 0, .max = 3, .kind = .invisible },
        .{ .min = 4, .max = 6, .kind = .invalid },
    }, cut);
}

test "text: an emoji's selectors, joiners and tags are not invisible" {
    if (!text.clusters.available) return;
    const drawn = [_][]const u8{
        "\u{2764}\u{fe0f}", // a red heart
        "1\u{fe0f}\u{20e3}", // a keycap
        "\u{1f469}\u{200d}\u{1f467}", // a family
        "\u{2764}\u{fe0f}\u{200d}\u{1f525}", // a heart on fire
        "\u{1f3f4}\u{e0067}\u{e0062}\u{e0065}\u{e006e}\u{e0067}\u{e007f}", // England's flag
    };
    for (drawn) |s| {
        const got = try marks(s);
        defer testing.allocator.free(got);
        for (got) |m| try testing.expectEqual(unusual.Kind.other, m.kind);
    }
    const heart = try marks("\u{2764}\u{fe0f}");
    defer testing.allocator.free(heart);
    try testing.expectEqualSlices(Mark, &.{.{ .min = 0, .max = 6, .kind = .other }}, heart);
    // the same where they hide
    const hidden = [_][]const u8{
        "a\u{200d}b",
        "\u{1f469}\u{200d}",
        "a\u{fe0f}",
        "1\u{fe0f}",
        "\u{2764}\u{fe0f}\u{fe0f}",
        "\u{1f600}\u{e0068}\u{e0069}\u{e007f}",
        "\u{1f3f4}\u{e0067}",
    };
    for (hidden) |s| {
        const got = try marks(s);
        defer testing.allocator.free(got);
        var found = false;
        for (got) |m| found = found or m.kind == .invisible;
        testing.expect(found) catch |err| {
            std.debug.print("not marked: {x}\n", .{s});
            return err;
        };
    }
}

test "text: characters that look like ASCII" {
    // Cyrillic a, Greek omicron, a full-width A, curly and prime quotes, a dash, a minus, the multiplication sign
    for ([_]u21{ 0x430, 0x3bf, 0xff21, 0x2019, 0x201c, 0x2013, 0x2212, 0xd7, 0x1d41a }) |c| try testing.expect(unusual.looksAscii(c));
    // accented letters, other Cyrillic, ideographs, kana, hangul, emoji
    for ([_]u21{ 'a', 0xe9, 0xfc, 0x436, 0x4e00, 0x3007, 0x4e36, 0x30ce, 0x3042, 0x3147, 0x2795, 0x1f600, 0x10ffff }) |c| try testing.expect(!unusual.looksAscii(c));
    try testing.expectEqual(unusual.Kind.invisible, unusual.kindOf(0x1680).?);
    try testing.expectEqual(unusual.Kind.invisible, unusual.kindOf(0x2800).?);
}

test "text: only the characters that hide or mislead" {
    const Case = struct { line: []const u8, kept: []const [2]usize };
    for ([_]Case{
        // a Cyrillic a in a Latin word, and one alone
        .{ .line = "p\u{430}y \u{430}", .kept = &.{ .{ 1, 3 }, .{ 5, 7 } } },
        // a word all of lookalikes, then a Russian and a mixed one
        .{ .line = "\u{441}\u{43e} \u{43c}\u{430}\u{436} \u{436}\u{430}x", .kept = &.{ .{ 0, 2 }, .{ 2, 4 }, .{ 14, 16 } } },
        .{ .line = "caf\u{e9} \u{4e2d}\u{6587}\u{ff0c} \u{1f600}", .kept = &.{} },
        .{ .line = "don\u{2019}t", .kept = &.{.{ 3, 6 }} },
        // digits and marks between do not make a word Latin
        .{ .line = "\u{436}_1\u{430}", .kept = &.{} },
        // invisible and invalid ones stay, and end a word
        .{ .line = "\u{436}\u{200b}\u{430}\xff", .kept = &.{ .{ 2, 5 }, .{ 5, 7 }, .{ 7, 8 } } },
        .{ .line = "", .kept = &.{} },
    }) |c| {
        var out: std.ArrayList(Mark) = .empty;
        defer out.deinit(testing.allocator);
        try unusual.find(testing.allocator, c.line, &out);
        unusual.keepMisleading(c.line, &out);
        try testing.expectEqual(c.kept.len, out.items.len);
        for (c.kept, out.items) |want, got| try testing.expectEqual(want, .{ got.min, got.max });
    }
}
