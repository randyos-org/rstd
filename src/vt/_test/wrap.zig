const std = @import("std");
const Screen = @import("../Screen.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn expectWraps(s: *const Screen, want: []const bool) !void {
    try testing.expectEqual(want.len, s.lineCount());
    for (want, 0..) |w, i| try testing.expectEqual(w, s.wrapped(i));
}

test "vt wrap: a line that ran past the edge is marked, one ended at the edge is not" {
    var s = try Screen.init(gpa, 5, 3, 10);
    defer s.deinit();
    s.feed("abcdefgh\r\nvwxyz\r\nk");
    try expectWraps(&s, &.{ true, false, false, false });
}

test "vt wrap: the mark goes into the history with its line, and moves when the screen scrolls" {
    var s = try Screen.init(gpa, 5, 2, 10);
    defer s.deinit();
    s.feed("abcdefghij\r\nk\r\nlmnopq");
    // abcde, fghij, k in the history; lmnop, q on the screen
    try expectWraps(&s, &.{ true, false, false, true, false });
    // scrolled down by RI at the top, the marks go down with their lines
    s.feed("\x1b[H\x1bM");
    try expectWraps(&s, &.{ true, false, false, false, true });
}

test "vt wrap: erasing a line to its end, or the screen, clears its mark" {
    var s = try Screen.init(gpa, 5, 3, 0);
    defer s.deinit();
    s.feed("abcdefghijkl");
    try expectWraps(&s, &.{ true, true, false });
    s.feed("\x1b[1;3H\x1b[K");
    try expectWraps(&s, &.{ false, true, false });
    s.feed("\x1b[1;2H\x1b[1K");
    try expectWraps(&s, &.{ false, true, false });
    s.feed("\x1b[2J");
    try expectWraps(&s, &.{ false, false, false });
}

test "vt wrap: the alternate screen has marks of its own; a resize keeps them" {
    var s = try Screen.init(gpa, 4, 2, 10);
    defer s.deinit();
    s.feed("abcdef");
    s.feed("\x1b[?1049h");
    try expectWraps(&s, &.{ false, false });
    s.feed("\x1b[?1049l");
    try expectWraps(&s, &.{ true, false });
    try s.resize(6, 3);
    try expectWraps(&s, &.{ true, false, false });
    // the cursor's line kept on a shorter screen pushes the first into the history
    try s.resize(6, 1);
    try testing.expectEqual(@as(usize, 1), s.history.count);
    try expectWraps(&s, &.{ true, false });
    // a reset clears the screen's marks and keeps the history's
    try s.resize(6, 2);
    s.feed("\x1b[Hghijklm");
    try expectWraps(&s, &.{ true, true, false });
    s.reset();
    try expectWraps(&s, &.{ true, false, false });
}
