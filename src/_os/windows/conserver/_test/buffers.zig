const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Buffer = @import("../Buffer.zig");
const Buffers = @import("../Buffers.zig");

const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn expectRow(s: *Screen, r: u16, want: []const u8) !void {
    var buf: [256]u8 = undefined;
    var n: usize = 0;
    for (s.row(r)) |cell| {
        if (cell.part == .right) continue;
        n += try std.unicode.utf8Encode(cell.char, buf[n..]);
    }
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, buf[0..n], " "));
}

test "conserver buffers: shown on the alternate screen and back" {
    var terminal = try Screen.init(gpa, 8, 3, 10);
    defer terminal.deinit();
    var b: Buffers = .init(&terminal);
    defer b.deinit(gpa);
    // a wide character in the last cells, with the wrap pending
    terminal.feed("old\r\none\r\n\x1b[32mtwo\r\n\x1b7ab\u{4E00}\u{4E00}\u{4E00}\x1b[3 q\x1b[4h");
    try expectEqual(1, terminal.history.count);
    const one = try b.add(gpa);
    try b.activate(gpa, one);
    try expect(terminal.on_alternate and one.screen == &terminal);
    try expectRow(&terminal, 0, "");
    try expect(!terminal.modes.insert and terminal.modes.cursor_shape == .block);
    terminal.feed("other\x1b[?7l\x1b[2;3r\x1b[?25l");
    // what is written behind is there afterward
    b.first.screen.feed("x");
    try b.activate(gpa, &b.first);
    try expect(!terminal.on_alternate and terminal.modes.insert and terminal.modes.autowrap and terminal.modes.cursor_visible);
    try expectEqual(.underline, terminal.modes.cursor_shape);
    try expectEqual(1, terminal.history.count);
    try expectRow(&terminal, 0, "two");
    try expectRow(&terminal, 1, "ab\u{4E00}\u{4E00}\u{4E00}");
    try expectRow(&terminal, 2, "x");
    try expectRow(one.screen, 0, "other");
    // the cursor the program saved is still its own
    terminal.feed("\x1b8\x1b[4lA");
    try expectRow(&terminal, 2, "A");
}

test "conserver buffers: sizes, closing, and a program on the alternate screen" {
    var terminal = try Screen.init(gpa, 8, 3, 0);
    defer terminal.deinit();
    var b: Buffers = .init(&terminal);
    defer b.deinit(gpa);
    terminal.feed("under\x1b[?1049h\x1b[Hfull\u{4E00}\u{4E00}");
    try expect(terminal.cursor.pending_wrap);
    const one = try b.add(gpa);
    const two = try b.add(gpa);
    const number = one.number;
    try b.activate(gpa, one);
    one.screen.feed("one");
    try b.activate(gpa, two);
    two.screen.feed("two");
    try terminal.resize(10, 4);
    try b.resize(10, 4);
    b.close(gpa, two.number);
    // the newest left is shown
    try expectEqual(number, b.active);
    try expectRow(&terminal, 0, "one");
    try expectEqual(10, one.screen.columns);
    b.close(gpa, number);
    try expectEqual(Buffer.main, b.active);
    // the program's own alternate screen is not left for it
    try expect(terminal.on_alternate);
    try expectRow(&terminal, 0, "full\u{4E00}\u{4E00}");
    terminal.feed("\x1b[?1049l");
    try expectRow(&terminal, 0, "under");
    try expectEqual(null, b.find(number));
}
