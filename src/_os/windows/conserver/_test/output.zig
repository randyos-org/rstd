const std = @import("std");
const Screen = @import("../../../../vt/Screen.zig");
const host = @import("../../../../vt/host.zig");
const output = @import("../output.zig");

fn expectRow(s: *Screen, r: u16, want: []const u8) !void {
    var buf: [256]u8 = undefined;
    var n: usize = 0;
    for (s.row(r)) |cell| {
        if (cell.part == .right) continue;
        n += try std.unicode.utf8Encode(cell.char, buf[n..]);
    }
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, buf[0..n], " "));
}

fn expectCursor(s: *const Screen, column: u16, row: u16) !void {
    try std.testing.expectEqual(column, s.cursor.column);
    try std.testing.expectEqual(row, s.cursor.row);
}

test "conserver output: without sequences, acting on control characters" {
    var s = try Screen.init(std.testing.allocator, 10, 6, 0);
    defer s.deinit();
    host.set(&s, host.newline, true);
    output.write(&s, .{}, 437, "a\tb\x1b[1m\ncd\x08e\r\n0123456789");
    try expectRow(&s, 0, "a       b\u{2190}");
    // a full row is left at once
    try expectRow(&s, 1, "[1m");
    try expectRow(&s, 2, "ce");
    try expectRow(&s, 3, "0123456789");
    try expectCursor(&s, 0, 4);
    output.write(&s, .{}, 437, "\u{4E00}\x08x\x00\u{9B}y\x01");
    try expectRow(&s, 4, "x ?y\u{263A}");
    host.set(&s, host.newline, false);
    output.write(&s, .{}, 437, "\nz");
    try expectCursor(&s, 6, 5);
}

test "conserver output: control characters shown, sequences read, no wrap" {
    var s = try Screen.init(std.testing.allocator, 10, 4, 0);
    defer s.deinit();
    output.write(&s, .{ .processed = false, .vt = true }, 437, "a\r\n\x7F");
    try expectRow(&s, 0, "a\u{266A}\u{25D9}\u{2302}");
    output.write(&s, .{ .vt = true }, 437, "\x1b[2;3Hb");
    try expectRow(&s, 1, "  b");
    output.write(&s, .{ .vt = true }, 437, "\x1b[3;10Hc");
    try std.testing.expect(s.cursor.pending_wrap);
    // a wrap left pending by sequences comes before the text
    output.write(&s, .{}, 437, "d");
    try expectRow(&s, 3, "d");
    host.set(&s, host.autowrap, false);
    output.write(&s, .{}, 437, "0123456789xyz");
    try expectRow(&s, 3, "d01234567z");
}
