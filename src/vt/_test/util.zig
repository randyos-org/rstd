const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Cell = @import("../cell.zig").Cell;

const testing = std.testing;

/// The lines of `s`'s history and screen as text, trailing blanks cut,
/// each ended by `|`.
pub fn text(s: *const Screen) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    for (0..s.lineCount()) |i| {
        try lineText(&out, s.line(i));
        try out.append(testing.allocator, '|');
    }
    return out.toOwnedSlice(testing.allocator);
}

fn lineText(out: *std.ArrayList(u8), cells: []const Cell) !void {
    var end = cells.len;
    while (end > 0 and cells[end - 1].char == ' ') end -= 1;
    for (cells[0..end]) |*c| {
        if (c.part == .right or c.part == .pad) continue;
        try appendChar(out, c.char);
        for (c.joined()) |m| try appendChar(out, m);
    }
}

fn appendChar(out: *std.ArrayList(u8), c: u21) !void {
    var buf: [4]u8 = undefined;
    const n = try std.unicode.utf8Encode(c, &buf);
    try out.appendSlice(testing.allocator, buf[0..n]);
}

pub fn expectText(s: *const Screen, want: []const u8) !void {
    const got = try text(s);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

pub fn expectCursor(s: *const Screen, row: u16, column: u16) !void {
    try testing.expectEqual(row, s.cursor.row);
    try testing.expectEqual(column, s.cursor.column);
}
