const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const columns = text.columns;
const wrap = text.wrap;

fn starts(line: []const u8, cols: u64) ![]u64 {
    var out: std.ArrayList(u64) = .empty;
    errdefer out.deinit(testing.allocator);
    try wrap.rowStarts(testing.allocator, line, cols, 4, &out);
    return out.toOwnedSlice(testing.allocator);
}

test "text: lines wrapped after spaces, long words cut" {
    // "one two " fits 8, "three" begins the second row
    const a = try starts("one two three four", 8);
    defer testing.allocator.free(a);
    try testing.expectEqualSlices(u64, &.{ 8, 14 }, a);
    try testing.expectEqual(@as(u64, 3), wrap.rowCount("one two three four", 8, 4));
    // a word longer than a row is cut
    const b = try starts("abcdefghij", 4);
    defer testing.allocator.free(b);
    try testing.expectEqualSlices(u64, &.{ 4, 8 }, b);
    // spaces at a row's end go past it
    const c = try starts("ab      cd", 4);
    defer testing.allocator.free(c);
    try testing.expectEqualSlices(u64, &.{8}, c);
    // a tab to its stop; a character of several bytes one column
    const d = try starts("\tx \u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}", 6);
    defer testing.allocator.free(d);
    try testing.expectEqualSlices(u64, &.{ 3, 15 }, d);
    try testing.expectEqual(@as(u64, 1), wrap.rowCount("short", 80, 4));
    try testing.expectEqual(@as(u64, 1), wrap.rowCount("no wrap at all", 0, 4));
}

test "text: columns with tabs to their stops" {
    var b = try Buffer.initText(testing.allocator, "\tab\tc\nxyz");
    defer b.deinit();
    try testing.expectEqual(@as(u64, 4), columns.of(&b, 1, 4));
    try testing.expectEqual(@as(u64, 8), columns.of(&b, 4, 4));
    try testing.expectEqual(@as(u64, 4), columns.between(&b, 1, 4, 4));
    try testing.expectEqual(@as(u64, 4), columns.offsetOn(&b, 0, 7, 4));
    try testing.expectEqual(@as(u64, 8), columns.offsetOn(&b, 1, 2, 4));
    try testing.expectEqual(@as(u64, 9), columns.offsetOn(&b, 1, 10, 4));
}
