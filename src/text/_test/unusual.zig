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
