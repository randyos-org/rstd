const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Selection = rstd.vt.Selection;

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
    try testing.expectEqual([2]usize{ 0, 8 }, sel.columnsOf(1, s.line(1)).?);
    try testing.expectEqual(@as(?[2]usize, null), sel.columnsOf(3, s.line(2)));
    try testing.expect(!sel.empty());
}

fn pt(line: usize, column: u16) Selection.Point {
    return .{ .line = line, .column = column };
}

test "vt selection: a line that wrapped copies as one, its blanks at the edge kept" {
    var s = try Screen.init(gpa, 5, 3, 10);
    defer s.deinit();
    s.feed("abcd efgh\r\nxy");
    try expectSelected(&s, .{ .anchor = pt(0, 0), .head = pt(2, 4) }, "abcd efgh\nxy");
    // ending on the wrapped line, its blanks go as at any end
    try expectSelected(&s, .{ .anchor = pt(0, 0), .head = pt(0, 4) }, "abcd");
}

test "vt selection: a word, a run of blanks or of other characters, across a wrap" {
    var s = try Screen.init(gpa, 12, 2, 0);
    defer s.deinit();
    s.feed("foo_1  bar.baz");
    const span = Selection.span;
    try testing.expectEqual([2]Selection.Point{ pt(0, 0), pt(0, 4) }, span(&s, pt(0, 2), .word));
    try testing.expectEqual([2]Selection.Point{ pt(0, 5), pt(0, 6) }, span(&s, pt(0, 6), .word));
    try testing.expectEqual([2]Selection.Point{ pt(0, 10), pt(0, 10) }, span(&s, pt(0, 10), .word));
    // "baz" runs on into the next line
    try testing.expectEqual([2]Selection.Point{ pt(0, 11), pt(1, 1) }, span(&s, pt(1, 0), .word));
    // the line is both, and a point past the text is the nearest cell
    try testing.expectEqual([2]Selection.Point{ pt(0, 0), pt(1, 11) }, span(&s, pt(0, 3), .line));
    try testing.expectEqual([2]Selection.Point{ pt(1, 11), pt(1, 11) }, span(&s, pt(9, 40), .cell));
    try expectSelected(&s, Selection.between(span(&s, pt(1, 0), .word), span(&s, pt(1, 0), .word)), "baz");
}

test "vt selection: between keeps the span it was begun on, whichever way it goes" {
    var s = try Screen.init(gpa, 20, 1, 0);
    defer s.deinit();
    s.feed("one two three");
    const from = Selection.span(&s, pt(0, 5), .word);
    try expectSelected(&s, Selection.between(from, Selection.span(&s, pt(0, 9), .word)), "two three");
    try expectSelected(&s, Selection.between(from, Selection.span(&s, pt(0, 1), .word)), "one two");
    try expectSelected(&s, Selection.between(from, Selection.span(&s, pt(0, 4), .word)), "two");
}
