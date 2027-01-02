const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const find = text.find;

test "text: find forward and backward" {
    var b = try text.Buffer.initText(testing.allocator, "One two ONE two one");
    defer b.deinit();
    const gpa = testing.allocator;
    try testing.expectEqual(text.Range{ .min = 0, .max = 3 }, (try find.forward(&b, gpa, "one", .{ .max = b.len() }, .{})).?);
    try testing.expectEqual(text.Range{ .min = 16, .max = 19 }, (try find.forward(&b, gpa, "one", .{ .min = 1, .max = b.len() }, .{ .match_case = true })).?);
    try testing.expectEqual(text.Range{ .min = 8, .max = 11 }, (try find.backward(&b, gpa, "one", .{ .max = 16 }, .{})).?);
    try testing.expectEqual(@as(?text.Range, null), try find.forward(&b, gpa, "three", .{ .max = b.len() }, .{}));
    // round from the end, and from the start
    try testing.expectEqual(text.Range{ .min = 0, .max = 3 }, (try find.wrapped(&b, gpa, "one", 17, false, .{})).?);
    try testing.expectEqual(text.Range{ .min = 16, .max = 19 }, (try find.wrapped(&b, gpa, "one", 0, true, .{})).?);
}

test "text: find across windows and pieces" {
    const gpa = testing.allocator;
    const big = try gpa.alloc(u8, 300_000);
    @memset(big, 'a');
    var b = try text.Buffer.initOwned(gpa, big, big);
    defer b.deinit();
    // a needle split between two pieces, at a window's edge
    try b.replace(.{ .min = 65_535, .max = 65_535 }, "ne");
    try b.replace(.{ .min = 65_535, .max = 65_535 }, "nee");
    try b.replace(.{ .min = 200_000, .max = 200_000 }, "needle");
    try testing.expectEqual(text.Range{ .min = 65_535, .max = 65_540 }, (try find.forward(&b, gpa, "neene", .{ .max = b.len() }, .{})).?);
    try testing.expectEqual(text.Range{ .min = 200_000, .max = 200_006 }, (try find.backward(&b, gpa, "needle", .{ .max = b.len() }, .{})).?);
    try testing.expectEqual(text.Range{ .min = 200_000, .max = 200_006 }, (try find.forward(&b, gpa, "needle", .{ .min = 65_536, .max = b.len() }, .{})).?);
}
