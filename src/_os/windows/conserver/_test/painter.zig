const std = @import("std");
const rstd = @import("rstd");
const cell = @import("../../../../vt/cell.zig");
const Painter = @import("../Painter.zig");
const Screen = rstd.vt.Screen;

const Cell = cell.Cell;

const columns = 12;

fn text(s: *Screen, r: u16, buf: []u8) []const u8 {
    const cells = s.row(r);
    for (cells, buf[0..cells.len]) |*c, *b| b.* = if (c.char < ' ') ' ' else @intCast(c.char);
    return std.mem.trimEnd(u8, buf[0..cells.len], " ");
}

fn paint(s: *Screen, column: u16, r: u16, cells: []const Cell) void {
    var painter: Painter = .begin(s);
    defer painter.end();
    painter.row(column, r, cells);
}

test "conserver painter: a screen filled with blanks does not wrap them on a narrower one" {
    var s = try Screen.init(std.testing.allocator, columns, 4, 100);
    defer s.deinit();
    const blank: [columns]Cell = @splat(.{});
    for (0..4) |r| paint(&s, 0, @intCast(r), &blank);
    s.feed("\x1b[H0123456789");
    try s.resize(6, 4);
    var buf: [columns]u8 = undefined;
    try std.testing.expectEqualStrings("012345", text(&s, 0, &buf));
    try std.testing.expectEqualStrings("6789", text(&s, 1, &buf));
    try std.testing.expectEqual(@as(usize, 0), s.history.count);
    try std.testing.expectEqual(@as(u16, 1), s.cursor.row);
    try std.testing.expectEqual(@as(u16, 4), s.cursor.column);
}

test "conserver painter: blanks at a row's end take what was there away, colored ones stay" {
    var s = try Screen.init(std.testing.allocator, columns, 2, 0);
    defer s.deinit();
    s.feed("\x1b[31mabcdefghijkl\x1b[2;3H");
    var cells: [8]Cell = @splat(.{});
    cells[0].char = 'X';
    paint(&s, 4, 0, &cells);
    var buf: [columns]u8 = undefined;
    try std.testing.expectEqualStrings("abcdX", text(&s, 0, &buf));
    try std.testing.expectEqual(cell.Style{}, s.row(0)[11].style);
    // the cursor and the program's look are as they were
    try std.testing.expectEqual(@as(u16, 2), s.cursor.column);
    s.feed("z");
    try std.testing.expectEqual(cell.Color{ .index = 1 }, s.row(1)[2].style.fg);

    const blue: cell.Style = .{ .bg = .{ .index = 4 } };
    paint(&s, 10, 0, &.{ .{ .style = blue }, .{ .style = blue } });
    try std.testing.expectEqual(blue, s.row(0)[11].style);
}
