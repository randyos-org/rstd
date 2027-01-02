//! Tests: column selections and aligned cursors.

const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const cursors = text.cursors;

fn expectText(buf: *const Buffer, want: []const u8) !void {
    const got = try buf.slice(testing.allocator, .{ .min = 0, .max = buf.len() });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "text: a column selection has a selection a line, short lines at their end" {
    var buf: Buffer = try .initText(testing.allocator, "abcdef\nab\n\tcdef\nabcdef");
    defer buf.deinit();
    const c = try cursors.column(testing.allocator, &buf, .{ .row = 3, .column = 5 }, .{ .row = 0, .column = 2 }, 4);
    defer testing.allocator.free(c.selections);
    try testing.expectEqual(@as(usize, 4), c.selections.len);
    try testing.expectEqual(@as(usize, 0), c.primary);
    // "abcdef": columns 5 to 2
    try testing.expectEqual(text.Selection{ .mark = 5, .cursor = 2 }, c.selections[0]);
    // "ab": both at its end
    try testing.expectEqual(text.Selection{ .mark = 9, .cursor = 9 }, c.selections[1]);
    // "\tcdef": the tab is columns 0 to 4, column 5 is after "c", and column 2 nearest its end
    try testing.expectEqual(text.Selection{ .mark = 12, .cursor = 11 }, c.selections[2]);
    try testing.expectEqual(text.Selection{ .mark = 21, .cursor = 18 }, c.selections[3]);
}

test "text: aligning the cursors puts spaces before the ones further left" {
    var buf: Buffer = try .initText(testing.allocator, "a = 1;\nlong = 2;\nab = 3;\n");
    defer buf.deinit();
    // at each "=", two on the second line
    try buf.setSelections(&.{ .at(2), .at(12), .at(14), .at(20) }, 0);
    try testing.expect(try cursors.alignCursors(testing.allocator, &buf, 4));
    try expectText(&buf, "a    = 1;\nlong = 2;\nab   = 3;\n");
    for ([_]usize{ 0, 1, 3 }) |i| try testing.expectEqual(@as(u64, 5), text.columns.of(&buf, buf.selections.items[i].cursor, 4));
    try testing.expect(!try cursors.alignCursors(testing.allocator, &buf, 4));
    try testing.expect(try buf.undo());
    try expectText(&buf, "a = 1;\nlong = 2;\nab = 3;\n");
}

test "text: cursors added above and below keep their columns" {
    var buf: Buffer = try .initText(testing.allocator, "abcdef\nab\nabcdef\nabcdef");
    defer buf.deinit();
    // after "abcd" on the third line
    try buf.setSelections(&.{.at(14)}, 0);
    try testing.expect(try cursors.addCursors(testing.allocator, &buf, false, 4));
    // the short line takes it at its end, keeping the column as its goal
    try testing.expectEqual(@as(usize, 2), buf.selections.items.len);
    try testing.expectEqual(@as(u64, 9), buf.selections.items[0].cursor);
    try testing.expectEqual(@as(usize, 1), buf.primary);
    try testing.expect(try cursors.addCursors(testing.allocator, &buf, false, 4));
    try testing.expectEqual(@as(usize, 3), buf.selections.items.len);
    try testing.expectEqual(@as(u64, 4), buf.selections.items[0].cursor);
    // none above the first line
    try testing.expect(!try cursors.addCursors(testing.allocator, &buf, false, 4));
    try testing.expect(try cursors.addCursors(testing.allocator, &buf, true, 4));
    try testing.expectEqual(@as(usize, 4), buf.selections.items.len);
    try testing.expectEqual(@as(u64, 21), buf.selections.items[3].cursor);
    try testing.expect(!try cursors.addCursors(testing.allocator, &buf, true, 4));
}

test "text: a column selection grows from the keyboard" {
    var buf: Buffer = try .initText(testing.allocator, "abcdef\nab\nabcdef");
    defer buf.deinit();
    try buf.setSelections(&.{.at(1)}, 0);
    var mode: cursors.ColumnMode = .start(&buf, 4);
    try testing.expect(!mode.holds(&buf));
    try mode.step(testing.allocator, &buf, .right, 4);
    try mode.step(testing.allocator, &buf, .down, 4);
    try mode.step(testing.allocator, &buf, .down, 4);
    try testing.expect(mode.holds(&buf));
    try testing.expectEqual(@as(usize, 3), buf.selections.items.len);
    try testing.expectEqual(text.Selection{ .mark = 1, .cursor = 2 }, buf.selections.items[0]);
    // "ab" holds columns 1 to 2
    try testing.expectEqual(text.Selection{ .mark = 8, .cursor = 9 }, buf.selections.items[1]);
    try testing.expectEqual(text.Selection{ .mark = 11, .cursor = 12 }, buf.selections.items[2]);
    try testing.expectEqual(@as(usize, 2), buf.primary);
    // no further down than the last line, nor right past the longest
    try mode.step(testing.allocator, &buf, .down, 4);
    try testing.expectEqual(@as(usize, 3), buf.selections.items.len);
    for (0..10) |_| try mode.step(testing.allocator, &buf, .right, 4);
    try testing.expectEqual(@as(u64, 6), mode.to.column);
    try mode.step(testing.allocator, &buf, .up, 4);
    try mode.step(testing.allocator, &buf, .up, 4);
    try testing.expectEqual(@as(usize, 1), buf.selections.items.len);
    try buf.setSelections(&.{.at(0)}, 0);
    try testing.expect(!mode.holds(&buf));
}
