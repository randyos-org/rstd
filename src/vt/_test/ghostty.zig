const std = @import("std");
const ghostty = @import("../ghostty.zig");

const c = ghostty.c;
const testing = std.testing;

test "vt ghostty: a terminal made and freed with a Zig allocator" {
    const gpa = testing.allocator;
    const a = ghostty.allocator(&gpa);
    var t: c.GhosttyTerminal = null;
    try ghostty.check(c.ghostty_terminal_new(&a, &t, 10, 2));
    defer c.ghostty_terminal_free(t);
    const text = "hi";
    c.ghostty_terminal_vt_write(t, text, text.len);
    var x: u16 = 0;
    try ghostty.check(c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_CURSOR_X, &x));
    try testing.expectEqual(@as(u16, 2), x);
}
