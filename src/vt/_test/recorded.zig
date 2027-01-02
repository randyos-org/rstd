//! What Windows' pseudo console wrote for `cmd.exe /d /c ...` on a console
//! of 20 by 5, recorded on Windows 11 (2026-12-22) through
//! `rstd.windows.conpty`, and the screen it makes.
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;

const start = "\x1b[?9001h\x1b[?1004h\x1b[?25l\x1b[2J\x1b[m\x1b[H";
const title = "\x1b]0;C:\\WINDOWS\\SYSTEM32\\cmd.exe\x07\x1b[?25h";
const end = "\x1b[?9001l\x1b[?1004l";

fn screenOf(bytes: []const u8) !Screen {
    var s = try Screen.init(gpa, 20, 5, 100);
    errdefer s.deinit();
    // fed in pieces, as a pipe hands them over
    var i: usize = 0;
    while (i < bytes.len) : (i += 7) s.feed(bytes[i..@min(i + 7, bytes.len)]);
    return s;
}

test "vt recorded: echo" {
    var s = try screenOf(start ++ "riptide-pty\r\n" ++ title ++ end);
    defer s.deinit();
    try util.expectText(&s, "riptide-pty|||||");
    try util.expectCursor(&s, 1, 0);
    try testing.expectEqualStrings("C:\\WINDOWS\\SYSTEM32\\cmd.exe", s.title());
    try testing.expect(s.modes.cursor_visible);
    try testing.expect(!s.modes.focus_events);
}

test "vt recorded: lines that scroll" {
    // for /l %i in (1,1,8) do @echo line %i
    var s = try screenOf(start ++ "line 1\r\n" ++ title ++ "line 2\r\nline 3\r\nline 4\r\nline 5\r\nline 6\r\nline 7\r\nline 8\r\n" ++ end);
    defer s.deinit();
    try util.expectText(&s, "line 1|line 2|line 3|line 4|line 5|line 6|line 7|line 8||");
    try testing.expectEqual(@as(usize, 4), s.history.count);
}

test "vt recorded: colors" {
    // echo ESC[31mred ESC[0m plain ESC[1;44mbold ESC[m
    var s = try screenOf(start ++ "\x1b[31m\x1b[Hred \x1b[mplain\x1b[44m\x1b[1m\x1b[1Cbold\r\n" ++ title ++ "\x1b[m" ++ end);
    defer s.deinit();
    try util.expectText(&s, "red plain bold|||||");
    const r = s.row(0);
    try testing.expectEqual(@as(u8, 1), r[0].style.fg.index);
    try testing.expect(r[4].style.fg == .default);
    try testing.expect(r[9].style.bg == .default);
    try testing.expect(r[10].style.bold);
    try testing.expectEqual(@as(u8, 4), r[10].style.bg.index);
}

test "vt recorded: a line longer than the screen wraps" {
    var s = try screenOf(start ++ "abcdefghijklmnopqrstuvwxyz0123456789\r\n" ++ title ++ end);
    defer s.deinit();
    try util.expectText(&s, "abcdefghijklmnopqrst|uvwxyz0123456789||||");
}
