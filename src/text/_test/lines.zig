const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const Selection = text.Selection;
const lines = text.lines;

fn expectText(b: *const Buffer, want: []const u8) !void {
    const got = try b.slice(testing.allocator, .{ .min = 0, .max = b.len() });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn expectSelection(b: *const Buffer, i: usize, mark: u64, cursor: u64) !void {
    try testing.expectEqual(mark, b.selections.items[i].mark);
    try testing.expectEqual(cursor, b.selections.items[i].cursor);
}

test "text: lines touched by selections, neighbors joined" {
    var b = try Buffer.initText(testing.allocator, "a\nb\nc\nd\ne\nf");
    defer b.deinit();
    // the second ends at line 3's start, which it does not touch
    try b.setSelections(&.{ .at(0), .{ .mark = 2, .cursor = 6 }, .at(10) }, 0);
    const blocks = try lines.touched(testing.allocator, &b);
    defer testing.allocator.free(blocks);
    try testing.expectEqualSlices(lines.Block, &.{ .{ .first = 0, .last = 2 }, .{ .first = 5, .last = 5 } }, blocks);
}

test "text: line comments go in at the least indentation and come out" {
    var b = try Buffer.initText(testing.allocator, "    a\n\n  b\nc");
    defer b.deinit();
    try b.setSelections(&.{.{ .mark = 0, .cursor = 10 }}, 0);
    try testing.expect(try lines.toggleComment(testing.allocator, &b, "//"));
    try expectText(&b, "  //   a\n\n  // b\nc");
    try testing.expect(try lines.toggleComment(testing.allocator, &b, "//"));
    try expectText(&b, "    a\n\n  b\nc");
    // one step each
    try testing.expect(try b.undo());
    try expectText(&b, "  //   a\n\n  // b\nc");
    // a line not commented among commented ones comments them all
    var c = try Buffer.initText(testing.allocator, "// a\nb");
    defer c.deinit();
    try c.setSelections(&.{.{ .mark = 0, .cursor = 6 }}, 0);
    try testing.expect(try lines.toggleComment(testing.allocator, &c, "//"));
    try expectText(&c, "// // a\n// b");
    var blank = try Buffer.initText(testing.allocator, "  \n");
    defer blank.deinit();
    try testing.expect(!try lines.toggleComment(testing.allocator, &blank, "//"));
}

test "text: lines move up and down, the last keeping no ending" {
    var b = try Buffer.initText(testing.allocator, "one\ntwo\r\nthree");
    defer b.deinit();
    try b.setSelections(&.{.at(14)}, 0);
    try testing.expect(try lines.move(testing.allocator, &b, false));
    try expectText(&b, "one\nthree\r\ntwo");
    try testing.expectEqual(@as(u64, 1), b.lineOf(b.primarySelection().cursor));
    try testing.expectEqual(@as(u64, 9), b.primarySelection().cursor);
    try testing.expect(try lines.move(testing.allocator, &b, false));
    try expectText(&b, "three\none\r\ntwo");
    try testing.expect(!try lines.move(testing.allocator, &b, false));
    try testing.expect(try lines.move(testing.allocator, &b, true));
    try expectText(&b, "one\nthree\r\ntwo");
    try testing.expect(try b.undo());
    try expectText(&b, "three\none\r\ntwo");
}

test "text: a selection of whole lines moves with them" {
    var b = try Buffer.initText(testing.allocator, "a\nb\nc\nd");
    defer b.deinit();
    // lines 1 and 2, selected to line 3's start
    try b.setSelections(&.{.{ .mark = 2, .cursor = 6 }}, 0);
    try testing.expect(try lines.move(testing.allocator, &b, true));
    try expectText(&b, "a\nd\nb\nc");
    try expectSelection(&b, 0, 4, 7);
    try testing.expect(try lines.move(testing.allocator, &b, false));
    try testing.expect(try lines.move(testing.allocator, &b, false));
    try expectText(&b, "b\nc\na\nd");
    try expectSelection(&b, 0, 0, 3);
}

test "text: lines are copied below themselves, the cursors going with them" {
    var b = try Buffer.initText(testing.allocator, "ab\ncd\nef");
    defer b.deinit();
    try b.setSelections(&.{ .at(1), .at(7) }, 0);
    try lines.duplicate(testing.allocator, &b);
    try expectText(&b, "ab\nab\ncd\nef\nef");
    try expectSelection(&b, 0, 4, 4);
    try expectSelection(&b, 1, 13, 13);
    try testing.expect(try b.undo());
    try expectText(&b, "ab\ncd\nef");
}

test "text: sorting the lines of a selection, or of the whole text" {
    var b = try Buffer.initText(testing.allocator, "d\nc\nb\na");
    defer b.deinit();
    try b.setSelections(&.{.{ .mark = 2, .cursor = 5 }}, 0);
    try testing.expect(try lines.sort(testing.allocator, &b));
    try expectText(&b, "d\nb\nc\na");
    try b.setSelections(&.{.at(0)}, 0);
    try testing.expect(try lines.sort(testing.allocator, &b));
    try expectText(&b, "a\nb\nc\nd");
    try testing.expect(!try lines.sort(testing.allocator, &b));
}

test "text: case of the selections, or of the word at a cursor" {
    var b = try Buffer.initText(testing.allocator, "one two_x three");
    defer b.deinit();
    try b.setSelections(&.{ .{ .mark = 0, .cursor = 3 }, .at(6) }, 0);
    try testing.expect(try lines.changeCase(testing.allocator, &b, .upper));
    try expectText(&b, "ONE TWO_X three");
    try expectSelection(&b, 0, 0, 3);
    try testing.expect(try lines.changeCase(testing.allocator, &b, .lower));
    try expectText(&b, "one two_x three");
    try testing.expect(!try lines.changeCase(testing.allocator, &b, .lower));
}
