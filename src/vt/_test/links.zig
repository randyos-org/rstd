//! Tests: links a program writes (`OSC 8`), the colors its questions are
//! answered with, and places pinned across a new size.

const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;

test "vt links: the cells of a link, and its address" {
    var s = try Screen.init(gpa, 12, 2, 0);
    defer s.deinit();
    s.feed("a\x1b]8;;https://example.com/x\x1b\\link\x1b]8;;\x1b\\b");
    const cells = s.line(0);
    try testing.expect(!cells[0].link);
    for (cells[1..5]) |c| try testing.expect(c.link);
    try testing.expect(!cells[5].link);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("https://example.com/x", s.hyperlink(&buf, 0, 3) orelse return error.TestExpectedLink);
    try testing.expectEqual(@as(?[]const u8, null), s.hyperlink(&buf, 0, 0));
    // an address longer than the buffer is none
    var small: [4]u8 = undefined;
    try testing.expectEqual(@as(?[]const u8, null), s.hyperlink(&small, 0, 3));
}

test "vt colors: the program's questions are answered with the host's" {
    var s = try Screen.init(gpa, 12, 2, 0);
    defer s.deinit();
    var basic = @import("../cell.zig").basic;
    basic[1] = .{ 0x12, 0x34, 0x56 };
    s.setColors(.{ .fg = .{ 0xff, 0xee, 0xdd }, .bg = .{ 0x10, 0x20, 0x30 }, .basic = basic });
    s.feed("\x1b]11;?\x1b\\\x1b]4;1;?\x1b\\");
    var buf: [Screen.max_replies]u8 = undefined;
    const got = s.takeReplies(&buf);
    try testing.expect(std.mem.find(u8, got, "11;rgb:1010/2020/3030") != null);
    try testing.expect(std.mem.find(u8, got, "4;1;rgb:1212/3434/5656") != null);
}

test "vt pins: a place follows its text as a narrower screen wraps it again" {
    var s = try Screen.init(gpa, 8, 3, 10);
    defer s.deinit();
    s.feed("abcdefgh\r\nxy");
    const p = try s.pin(.{ .line = 0, .column = 6 });
    defer s.unpin(p);
    try s.resize(4, 3);
    try util.expectText(&s, "abcd|efgh|xy|");
    const at = s.pinned(p) orelse return error.TestExpectedPin;
    try testing.expectEqual(@as(usize, 1), at.line);
    try testing.expectEqual(@as(u16, 2), at.column);
}
