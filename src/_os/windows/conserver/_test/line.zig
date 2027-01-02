//! A line edited on a screen, without a console: what is read, and what the
//! screen shows.
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Decoder = @import("../Decoder.zig");
const Input = @import("../Input.zig");
const Line = @import("../Line.zig");

const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

const Fixture = struct {
    screen: Screen,
    in: Input,
    keys: Decoder = .{},
    line: Line = .{ .insert = true },

    fn init(self: *Fixture, columns: u16, rows: u16) !void {
        self.* = .{ .screen = try Screen.init(gpa, columns, rows, 100), .in = undefined };
        self.in = .{ .gpa = gpa, .screen = &self.screen, .page = 65001 };
    }

    fn deinit(self: *Fixture) void {
        self.line.deinit(gpa);
        self.in.deinit();
        self.keys.deinit(gpa);
        self.screen.deinit();
    }

    fn typed(self: *Fixture, bytes: []const u8) !Line.State {
        try self.keys.feed(&self.in, bytes);
        return self.line.take(gpa, &self.in, &self.screen);
    }

    fn expectText(self: *Fixture, want: []const u8) !void {
        const text = try std.unicode.wtf16LeToWtf8Alloc(gpa, self.line.text.items);
        defer gpa.free(text);
        try std.testing.expectEqualStrings(want, text);
    }

    /// The rows, their trailing blanks off, and the cursor.
    fn expectScreen(self: *Fixture, rows: []const []const u8, column: u16, row: u16) !void {
        for (rows, 0..) |want, r| {
            var buf: [400]u8 = undefined;
            var n: usize = 0;
            for (self.screen.row(@intCast(r))) |cell| {
                if (cell.part != .right) n += try std.unicode.utf8Encode(if (cell.char == 0) ' ' else cell.char, buf[n..]);
            }
            try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, buf[0..n], " "));
        }
        try expectEqual(column, self.screen.cursor.column);
        try expectEqual(row, self.screen.cursor.row);
    }
};

test "conserver line: typing in the middle and over the edge" {
    var f: Fixture = undefined;
    try f.init(10, 4);
    defer f.deinit();
    f.screen.feed("> ");
    try expectEqual(.editing, try f.typed("hello"));
    try f.expectScreen(&.{"> hello"}, 7, 0);
    _ = try f.typed("\x1b[D\x1b[DXYZ12");
    try f.expectText("helXYZ12lo");
    try f.expectScreen(&.{ "> helXYZ12", "lo" }, 0, 1);
    _ = try f.typed("\x7F\x7F\x7F\x7F");
    try f.expectScreen(&.{ "> helXlo", "" }, 6, 0);
    try expectEqual(.entered, try f.typed("\r"));
    try f.expectText("helXlo");
}

test "conserver line: words, the ends and a line taken back" {
    var f: Fixture = undefined;
    try f.init(20, 4);
    defer f.deinit();
    _ = try f.typed("one two three\x1b[1;5D\x1b[1;5D");
    try f.expectScreen(&.{"one two three"}, 4, 0);
    _ = try f.typed("\x1b[1;5F");
    try f.expectScreen(&.{"one"}, 4, 0);
    _ = try f.typed("\x08");
    try f.expectText("");
    _ = try f.typed("abc\x1b[H\x1b[3~\x1b[C\x1b[2~d");
    try f.expectText("bd");
    _ = try f.typed("\x1b");
    try f.expectScreen(&.{""}, 0, 0);
}

test "conserver line: at the last row it scrolls, and a long one shows around the cursor" {
    var f: Fixture = undefined;
    try f.init(5, 3);
    defer f.deinit();
    f.screen.feed("a\r\nb\r\n>");
    _ = try f.typed("123456");
    try f.expectScreen(&.{ "b", ">1234", "56" }, 2, 2);
    _ = try f.typed("7890abcdefg");
    try f.expectScreen(&.{ "567890"[0..5], "0abcd", "efg" }, 3, 2);
    _ = try f.typed("\x1b[H");
    try f.expectScreen(&.{ " 1234", "56789", "0abcd" }, 1, 0);
    _ = try f.typed("\x1b");
    try f.expectScreen(&.{ "", "", "" }, 1, 0);
}

test "conserver line: a key that wakes the program, and its own text" {
    var f: Fixture = undefined;
    try f.init(10, 4);
    defer f.deinit();
    f.screen.feed("abcdefgh>hello");
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    try f.line.begin(gpa, &f.screen, L("hello"));
    f.line.wakeup = 1 << 9;
    _ = try f.typed("\x7F");
    try f.expectScreen(&.{ "abcdefgh>h", "ell" }, 3, 1);
    try expectEqual(Line.State{ .woken = 0 }, try f.typed("\x1b[D\tx"));
    try f.expectText("hel\t");
    try f.expectScreen(&.{ "abcdefgh>h", "el" }, 2, 1);
}

test "conserver line: another width while it is edited" {
    var f: Fixture = undefined;
    try f.init(10, 4);
    defer f.deinit();
    f.screen.feed("> ");
    _ = try f.typed("0123456789");
    f.line.beforeResize(&f.screen);
    try f.screen.resize(6, 4);
    try f.line.afterResize(gpa, &f.in, &f.screen);
    try f.expectScreen(&.{ "> 0123", "456789" }, 0, 2);
}
