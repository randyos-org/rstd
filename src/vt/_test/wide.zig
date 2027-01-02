const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Selection = rstd.vt.Selection;
const cell = @import("../cell.zig");
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// Row `r`'s parts: `.` whole, `<` left, `>` right, `_` padding.
fn expectParts(s: *const Screen, r: u16, want: []const u8) !void {
    var got: [64]u8 = undefined;
    for (s.row(r), 0..) |c, i| got[i] = switch (c.part) {
        .whole => '.',
        .left => '<',
        .right => '>',
        .pad => '_',
    };
    try testing.expectEqualStrings(want, got[0..s.columns]);
}

test "vt wide: a wide character takes two cells and moves the cursor two" {
    var s = try Screen.init(gpa, 6, 2, 0);
    defer s.deinit();
    s.feed("a\xe4\xb8\x80b");
    try util.expectText(&s, "a\xe4\xb8\x80b||");
    try expectParts(&s, 0, ".<>...");
    try util.expectCursor(&s, 0, 4);
}

test "vt wide: one that does not fit at the end of a line goes to the next, the last column padding" {
    var s = try Screen.init(gpa, 5, 2, 0);
    defer s.deinit();
    s.feed("abcd\xe4\xb8\x80");
    try util.expectText(&s, "abcd|\xe4\xb8\x80|");
    try expectParts(&s, 0, "...._");
    try testing.expect(s.wrapped(0));
    try util.expectCursor(&s, 1, 2);
    // copied, the padding is not there
    const sel: Selection = .{ .anchor = .{ .line = 0, .column = 0 }, .head = .{ .line = 1, .column = 1 } };
    const got = try sel.text(gpa, &s);
    defer gpa.free(got);
    try testing.expectEqualStrings("abcd\xe4\xb8\x80", got);
}

test "vt wide: at the last two columns, the next character wraps" {
    var s = try Screen.init(gpa, 4, 2, 0);
    defer s.deinit();
    s.feed("ab\xe4\xb8\x80");
    try util.expectCursor(&s, 0, 3);
    try testing.expect(s.cursor.pending_wrap);
    s.feed("c");
    try util.expectText(&s, "ab\xe4\xb8\x80|c|");
    // without autowrap, one at the last column does not fit and is not drawn
    s.feed("\x1b[?7l\x1b[2;4H\xe4\xba\x8c");
    try expectParts(&s, 1, "....");
}

test "vt wide: writing over half of a wide character blanks the other half" {
    var s = try Screen.init(gpa, 6, 1, 0);
    defer s.deinit();
    s.feed("\xe4\xb8\x80\xe4\xba\x8c");
    try expectParts(&s, 0, "<><>..");
    // over the right half of the first
    s.feed("\x1b[1;2Hx");
    try util.expectText(&s, " x\xe4\xba\x8c|");
    try expectParts(&s, 0, "..<>..");
    // a wide one over the right half of a wide one and the next
    s.feed("\x1b[1;2H\xe4\xb8\x89");
    try util.expectText(&s, " \xe4\xb8\x89|");
    try expectParts(&s, 0, ".<>...");
}

test "vt wide: erasing, deleting and inserting leave no half alone" {
    var s = try Screen.init(gpa, 6, 1, 0);
    defer s.deinit();
    s.feed("\xe4\xb8\x80\xe4\xba\x8cab\x1b[1;2H\x1b[K");
    try util.expectText(&s, "|");
    s.feed("\x1b[1;1H\xe4\xb8\x80\xe4\xba\x8cab\x1b[1;4H\x1b[1K");
    try util.expectText(&s, "    ab|");
    s.feed("\x1b[2K\x1b[1;1H\xe4\xb8\x80b\x1b[1;1H\x1b[P");
    try util.expectText(&s, " b|");
    try expectParts(&s, 0, "......");
    // inserted blanks push a wide character off the end
    s.feed("\x1b[1;1Habcd\xe4\xb8\x80\x1b[1;1H\x1b[@");
    try util.expectText(&s, " abcd|");
    try expectParts(&s, 0, "......");
    s.feed("\x1b[1;3H\xe4\xb8\x80\x1b[1;4H\x1b[X");
    try util.expectText(&s, " a  d|");
}

test "vt wide: a combining mark joins the character before it" {
    var s = try Screen.init(gpa, 6, 1, 0);
    defer s.deinit();
    s.feed("e\xcc\x81x");
    try util.expectText(&s, "e\xcc\x81x|");
    try testing.expectEqualSlices(u21, &.{0x0301}, s.row(0)[0].joined());
    try util.expectCursor(&s, 0, 2);
    // after the cursor has moved back over a wide character, to it
    s.feed("\x1b[1;1H\xe4\xb8\x80\xcc\x81");
    try testing.expectEqualSlices(u21, &.{0x0301}, s.row(0)[0].joined());
    try util.expectCursor(&s, 0, 2);
    // at the line's start it has nothing to join and is dropped
    s.feed("\r\xcc\x81");
    try util.expectText(&s, "\xe4\xb8\x80\xcc\x81|");
    // ASCII joins nothing, as in Windows Terminal
    s.feed("\x1b[2K\r\xd8\x80a");
    try util.expectText(&s, "\xd8\x80a|");
}

test "vt wide: U+FE0F makes the character wide, a ZWJ sequence one character" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    // heart, U+FE0F
    s.feed("\xe2\x9d\xa4\xef\xb8\x8fa");
    try expectParts(&s, 0, "<>......");
    try util.expectCursor(&s, 0, 3);
    // man, ZWJ, laptop
    s.feed("\r\x1b[K\xf0\x9f\x91\xa8\xe2\x80\x8d\xf0\x9f\x92\xbb");
    try testing.expectEqualSlices(u21, &.{ 0x200d, 0x1f4bb }, s.row(0)[0].joined());
    try util.expectCursor(&s, 0, 2);
    // two flags
    s.feed("\r\x1b[K\xf0\x9f\x87\xaf\xf0\x9f\x87\xb5\xf0\x9f\x87\xba\xf0\x9f\x87\xb8");
    try expectParts(&s, 0, "<><>....");
    // more marks than a cell keeps are dropped, the character stays one
    s.feed("\r\x1b[Ka" ++ "\xcc\x81\xcc\x82\xcc\x83\xcc\x84" ++ "\xcc\x81\xcc\x82\xcc\x83\xcc\x84" ++ "\xcc\x81\xcc\x82" ++ "b");
    try testing.expectEqual(@as(usize, cell.max_marks), s.row(0)[0].joined().len);
    try util.expectCursor(&s, 0, 2);
}

test "vt wide: an emoji of ten code points is whole in one character" {
    var s = try Screen.init(testing.allocator, 8, 1, 0);
    defer s.deinit();
    const kiss = "\u{1F469}\u{1F3FB}\u{200D}\u{2764}\u{FE0F}\u{200D}\u{1F48B}\u{200D}\u{1F469}\u{1F3FF}";
    s.feed(kiss ++ "a");
    try testing.expectEqual(@as(usize, 9), s.row(0)[0].joined().len);
    try testing.expectEqual(@as(u21, 'a'), s.row(0)[2].char);
}

test "vt wide: selection takes wide characters whole, and their marks" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("a\xe4\xb8\x80e\xcc\x81");
    // from the right half of the wide character
    const sel: Selection = .{ .anchor = .{ .line = 0, .column = 2 }, .head = .{ .line = 0, .column = 3 } };
    try testing.expectEqual([2]usize{ 1, 4 }, sel.columnsOf(0, s.row(0)).?);
    const got = try sel.text(gpa, &s);
    defer gpa.free(got);
    try testing.expectEqualStrings("\xe4\xb8\x80e\xcc\x81", got);
    // a word goes on across a wide character
    try testing.expectEqual([2]Selection.Point{ .{ .line = 0, .column = 0 }, .{ .line = 0, .column = 3 } }, Selection.span(&s, .{ .line = 0, .column = 2 }, .word));
}

test "vt wide: a narrower screen wraps a wide character it would cut onto the next line" {
    var s = try Screen.init(gpa, 5, 1, 10);
    defer s.deinit();
    s.feed("abc\xe4\xb8\x80");
    try s.resize(4, 1);
    try util.expectText(&s, "abc|\xe4\xb8\x80|");
    try testing.expect(s.wrapped(0));
    try expectParts(&s, 0, "<>..");
}
