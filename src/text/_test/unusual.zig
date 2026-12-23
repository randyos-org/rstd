const std = @import("std");
const text = @import("../__root__.zig");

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
