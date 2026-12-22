const std = @import("std");
const Screen = @import("../Screen.zig");
const Selection = @import("../Selection.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn expectSelected(s: *const Screen, sel: Selection, want: []const u8) !void {
    const got = try sel.text(gpa, s);
    defer gpa.free(got);
    try testing.expectEqualStrings(want, got);
}

test "vt selection: text in reading order across the history and the screen" {
    var s = try Screen.init(gpa, 6, 2, 10);
    defer s.deinit();
    s.feed("first\r\nsecond\r\nthird");
    // line 0 is in the history
    try testing.expectEqual(@as(usize, 1), s.history.count);
    try expectSelected(&s, .{ .anchor = .{ .line = 0, .column = 2 }, .head = .{ .line = 2, .column = 1 } }, "rst\nsecond\nth");
    // begun at its end, the same text
    try expectSelected(&s, .{ .anchor = .{ .line = 2, .column = 1 }, .head = .{ .line = 0, .column = 2 } }, "rst\nsecond\nth");
    // one cell
    try expectSelected(&s, .{ .anchor = .{ .line = 1, .column = 0 }, .head = .{ .line = 1, .column = 0 } }, "s");
}

test "vt selection: blanks at the ends of lines are left out, empty lines kept" {
    var s = try Screen.init(gpa, 8, 3, 0);
    defer s.deinit();
    s.feed("a b\r\n\r\n  c");
    const sel: Selection = .{ .anchor = .{ .line = 0, .column = 0 }, .head = .{ .line = 2, .column = 7 } };
    try expectSelected(&s, sel, "a b\n\n  c");
    try testing.expectEqual([2]usize{ 0, 8 }, sel.columnsOf(1, 8).?);
    try testing.expectEqual(@as(?[2]usize, null), sel.columnsOf(3, 8));
    try testing.expect(!sel.empty());
}
