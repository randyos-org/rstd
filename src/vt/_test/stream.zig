//! Tests: how output is read, as the screen shows it: sequences and
//! characters split across feeds, broken UTF-8, the ends of an OSC, and
//! strings that draw nothing.

const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;

test "vt stream: a sequence and a character split across feeds" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("\x1b[3");
    s.feed("1ma\xe2\x94");
    s.feed("\x80");
    try util.expectText(&s, "a\u{2500}|");
    try testing.expectEqual(@as(u8, 1), s.row(0)[0].style.fg.index);
}

test "vt stream: broken UTF-8 draws U+FFFD" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("\xc3a\x80");
    try util.expectText(&s, "\u{fffd}a\u{fffd}|");
}

test "vt stream: an OSC ended by BEL or by ESC backslash, and DCS strings, draw nothing" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("\x1b]0;one\x07x\x1b]2;two\x1b\\y\x1bPq#0;2;0;0;0\x1b\\z");
    try util.expectText(&s, "xyz|");
    try testing.expectEqualStrings("two", s.title());
}

test "vt stream: a control character inside a CSI is carried out, the CSI goes on" {
    var s = try Screen.init(gpa, 8, 3, 0);
    defer s.deinit();
    s.feed("abc\x1b[3\r;2Hx");
    try util.expectText(&s, "abc|| x|");
}
