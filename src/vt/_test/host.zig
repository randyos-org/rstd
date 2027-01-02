const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const host = rstd.vt.host;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "vt host: modes set outside the output, and kept by a full reset" {
    var s = try Screen.init(std.testing.allocator, 10, 4, 0);
    defer s.deinit();
    s.feed("ab\ncd");
    try expectEqual(4, s.cursor.column);
    host.set(&s, host.newline, true);
    s.feed("\nef");
    try expectEqual(2, s.cursor.column);
    host.set(&s, host.autowrap, false);
    try expect(!s.modes.autowrap);
    s.feed("\x1bc");
    try expect(host.isSet(&s, host.newline));
    s.feed("\x1b[20l");
    try expect(!host.isSet(&s, host.newline));
}

test "vt host: the cursor put in a scroll region, the pen and the title" {
    var s = try Screen.init(std.testing.allocator, 10, 6, 0);
    defer s.deinit();
    s.feed("\x1b[3;5r\x1b[?6h\x1b[1;4m");
    host.setCursor(&s, 4, 5);
    try expectEqual(4, s.cursor.column);
    try expectEqual(5, s.cursor.row);
    try expect(host.isSet(&s, host.origin));
    try expect(host.pen(&s).bold and host.pen(&s).underline);
    const n = s.title_count;
    host.setTitle(&s, "one\x07two");
    try std.testing.expectEqualStrings("one\x07two", s.title());
    try expectEqual(n + 1, s.title_count);
    // half a sequence of the program's is given up
    s.feed("\x1b[3");
    host.setCursor(&s, 1, 1);
    s.feed("x");
    try expectEqual('x', s.row(1)[1].char);
    host.put(&s, "yz");
    try expectEqual(2, s.cursor.column);
    try expectEqual(4, host.cursor(&s).column);
    s.refresh();
    try expectEqual(4, s.cursor.column);
}
