const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const paletteRgb = @import("../cell.zig").paletteRgb;
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;
const expectText = util.expectText;
const expectCursor = util.expectCursor;

test "vt screen: text wraps at the last column and scrolls into the history" {
    var s = try Screen.init(gpa, 4, 2, 10);
    defer s.deinit();
    s.feed("abcdefghij");
    try expectText(&s, "abcd|efgh|ij|");
    try expectCursor(&s, 1, 2);
}

test "vt screen: the history keeps its limit, the oldest lines going first" {
    var s = try Screen.init(gpa, 4, 1, 2);
    defer s.deinit();
    s.feed("1\r\n2\r\n3\r\n4");
    try expectText(&s, "2|3|4|");
}

test "vt screen: writing the last column waits to wrap until the next character" {
    var s = try Screen.init(gpa, 3, 2, 0);
    defer s.deinit();
    s.feed("abc");
    try expectCursor(&s, 0, 2);
    s.feed("\r\nx");
    try expectText(&s, "abc|x|");
}

test "vt screen: cursor movement and erasing" {
    var s = try Screen.init(gpa, 6, 3, 0);
    defer s.deinit();
    s.feed("aaaaaa\r\nbbbbbb\r\ncccccc");
    s.feed("\x1b[2;3H\x1b[K");
    try expectText(&s, "aaaaaa|bb|cccccc|");
    s.feed("\x1b[1J");
    try expectText(&s, "||cccccc|");
    s.feed("\x1b[3;2H\x1b[2X");
    try expectText(&s, "||c  ccc|");
    s.feed("\x1b[2J\x1b[Hx\x1b[3Cy\x1b[2Dz");
    try expectText(&s, "x  zy|||");
}

test "vt screen: inserting and deleting characters and lines" {
    var s = try Screen.init(gpa, 5, 3, 0);
    defer s.deinit();
    s.feed("abcde\r\nfghij\r\nklmno");
    s.feed("\x1b[1;2H\x1b[2@");
    try expectText(&s, "a  bc|fghij|klmno|");
    s.feed("\x1b[1P");
    try expectText(&s, "a bc|fghij|klmno|");
    s.feed("\x1b[2;1H\x1b[L");
    try expectText(&s, "a bc||fghij|");
    s.feed("\x1b[M\x1b[M");
    try expectText(&s, "a bc|||");
}

test "vt screen: a scrolling region keeps the lines outside it" {
    var s = try Screen.init(gpa, 3, 4, 10);
    defer s.deinit();
    s.feed("top\r\n1\r\n2\r\nbot");
    s.feed("\x1b[2;3r\x1b[3;1H\nx");
    // nothing goes into the history from a region below the top
    try expectText(&s, "top|2|x|bot|");
    s.feed("\x1b[2;1H\x1bM");
    try expectText(&s, "top||2|bot|");
}

test "vt screen: the alternate screen leaves the main one and its cursor as they were" {
    var s = try Screen.init(gpa, 4, 2, 10);
    defer s.deinit();
    s.feed("main\r\nok");
    s.feed("\x1b[?1049h\x1b[Hfull\r\nscr\r\nmore");
    try testing.expect(s.on_alternate);
    try expectText(&s, "scr|more|");
    s.feed("\x1b[?1049l");
    try expectText(&s, "main|ok|");
    try expectCursor(&s, 1, 2);
}

test "vt screen: styles from SGR" {
    var s = try Screen.init(gpa, 6, 1, 0);
    defer s.deinit();
    s.feed("\x1b[1;31ma\x1b[38;5;200;48;2;1;2;3mb\x1b[22;39mc\x1b[0md");
    const r = s.row(0);
    try testing.expect(r[0].style.bold);
    try testing.expectEqual(@as(u8, 1), r[0].style.fg.index);
    try testing.expectEqual(@as(u8, 200), r[1].style.fg.index);
    try testing.expectEqual([3]u8{ 1, 2, 3 }, r[1].style.bg.rgb);
    try testing.expect(!r[2].style.bold);
    try testing.expect(r[2].style.fg == .default);
    try testing.expect(r[2].style.bg == .rgb);
    try testing.expect(r[3].style.bg == .default);
}

test "vt screen: the title, and answers to the program's questions" {
    var s = try Screen.init(gpa, 10, 3, 0);
    defer s.deinit();
    s.feed("\x1b]0;my title\x07\x1b[2;4H\x1b[6n\x1b[c");
    try testing.expectEqualStrings("my title", s.title());
    var buf: [64]u8 = undefined;
    // libghostty-vt answers as a VT220 with colors
    try testing.expectEqualStrings("\x1b[2;4R\x1b[?62;22c", s.takeReplies(&buf));
    try testing.expectEqualStrings("", s.takeReplies(&buf));
}

test "vt screen: modes" {
    var s = try Screen.init(gpa, 4, 2, 0);
    defer s.deinit();
    s.feed("\x1b[?25l\x1b[?1h\x1b[?2004h");
    try testing.expect(!s.modes.cursor_visible);
    try testing.expect(s.modes.application_cursor);
    try testing.expect(s.modes.bracketed_paste);
    s.feed("\x1b[?7labcdef");
    try expectText(&s, "abcf||");
}

test "vt screen: a smaller size keeps the cursor's line, the lines above going into the history" {
    var s = try Screen.init(gpa, 4, 3, 10);
    defer s.deinit();
    s.feed("1\r\n2\r\n3");
    try s.resize(2, 2);
    try expectText(&s, "1|2|3|");
    try expectCursor(&s, 1, 1);
    try s.resize(5, 3);
    try expectText(&s, "1|2|3||");
}

test "vt palette: xterm's 256 colors" {
    try testing.expectEqual([3]u8{ 205, 0, 0 }, paletteRgb(1));
    try testing.expectEqual([3]u8{ 0, 0, 0 }, paletteRgb(16));
    try testing.expectEqual([3]u8{ 255, 255, 255 }, paletteRgb(231));
    try testing.expectEqual([3]u8{ 95, 135, 175 }, paletteRgb(16 + 36 + 12 + 3));
    try testing.expectEqual([3]u8{ 238, 238, 238 }, paletteRgb(255));
}

test "vt screen: the cursor's shape and blinking by DECSCUSR and mode 12" {
    var s = try Screen.init(gpa, 4, 2, 0);
    defer s.deinit();
    try testing.expectEqual(Screen.CursorShape.block, s.modes.cursor_shape);
    try testing.expect(!s.modes.cursor_blink);
    s.feed("\x1b[5 q");
    try testing.expectEqual(Screen.CursorShape.bar, s.modes.cursor_shape);
    try testing.expect(s.modes.cursor_blink);
    s.feed("\x1b[4 q");
    try testing.expectEqual(Screen.CursorShape.underline, s.modes.cursor_shape);
    try testing.expect(!s.modes.cursor_blink);
    s.feed("\x1b[?12h");
    try testing.expect(s.modes.cursor_blink);
    // out of range leaves it, 0 is the defaults
    s.feed("\x1b[9 q");
    try testing.expectEqual(Screen.CursorShape.underline, s.modes.cursor_shape);
    s.feed("\x1b[0 q");
    try testing.expectEqual(Screen.CursorShape.block, s.modes.cursor_shape);
    try testing.expect(!s.modes.cursor_blink);
}

test "vt history: counts every line kept, those dropped at its limit too" {
    var s = try Screen.init(gpa, 4, 1, 2);
    defer s.deinit();
    s.feed("1\r\n2\r\n3\r\n4");
    try testing.expectEqual(@as(usize, 2), s.history.count);
    try testing.expectEqual(@as(u64, 3), s.history.total);
    try s.resize(3, 1);
    try testing.expectEqual(@as(u64, 3), s.history.total);
}

test "vt history: a scroll region pushes no line, unless it is the whole screen" {
    var s = try Screen.init(gpa, 4, 4, 50);
    defer s.deinit();
    s.feed("1\r\n2\r\n3\r\n4");
    try testing.expectEqual(@as(u64, 0), s.history.total);
    // the bottom two rows scroll, and the top three
    s.feed("\x1b[3;4r\x1b[4;1H\n\n\n\x1b[1;3r\x1b[3;1H\n\n\x1b[r");
    try testing.expectEqual(@as(u64, s.kept), s.history.total);
    // the whole screen
    s.feed("\x1b[4;1H\n\n");
    try testing.expectEqual(@as(u64, s.kept), s.history.total);
    try testing.expect(s.history.total >= 2);
    // a reverse index at the top pushes nothing
    s.feed("\x1b[1;1H\x1bM\x1bM");
    try testing.expectEqual(@as(u64, s.kept), s.history.total);
}

test "vt history: one change past the whole history leaves none of the lines before it" {
    const names = "abcd";
    var lost = false;
    // columns by the limit: a page holds more lines of fewer columns
    for ([_][2]u16{ .{ 80, 50 }, .{ 47, 2000 } }) |size| {
        const limit = size[1];
        for ([_]usize{ 0, 3, 40, 60, 400, 900, 1500, 2004, 5000, 20000 }) |n| {
            var s = try Screen.init(gpa, size[0], 4, limit);
            defer s.deinit();
            s.feed("a\r\nb\r\nc\r\nd");
            var burst: std.ArrayList(u8) = .empty;
            defer burst.deinit(gpa);
            for (0..n) |_| try burst.appendSlice(gpa, "\r\ny");
            s.feed(burst.items);
            // as a view moves the lines it holds
            const dropped: usize = @intCast(s.history.total - s.history.count);
            for (names, 0..) |name, i| {
                if (i >= dropped) try testing.expectEqual(@as(u21, name), s.line(i - dropped)[0].char);
                if (n > limit + i) try testing.expect(i < dropped);
            }
            if (s.kept < n) lost = true;
            try testing.expectEqual(@min(n, limit), s.history.count);
        }
    }
    // the terminal let the first of them go itself
    try testing.expect(lost);
}

test "vt history: as many lines as its limit, at any width and after a new one" {
    // columns by the limit, and the columns it is resized to: many pages, and fewer or more lines to one
    for ([_][3]u16{ .{ 80, 2000, 40 }, .{ 40, 2000, 80 }, .{ 200, 5000, 47 }, .{ 30, 100, 31 } }) |size| {
        const limit = size[1];
        var s = try Screen.init(gpa, size[0], 4, limit);
        defer s.deinit();
        for ([_]u16{ size[0], size[2] }) |columns| {
            try s.resize(columns, 4);
            try testing.expectEqual(@min(s.kept, limit), s.history.count);
            // past the limit by up to several pages, seldom at a page's end
            for (0..40) |i| {
                for (0..331) |_| s.feed("y\r\n");
                if ((i + 1) * 331 >= limit) try testing.expectEqual(limit, s.history.count);
            }
        }
        // the memory past the limit is a page's
        try testing.expect(s.kept <= limit + 2 * (400_000 / 8 / (@as(usize, size[2]) + 1)));
        try s.resize(size[0], 4);
        try testing.expectEqual(limit, s.history.count);
    }
}
