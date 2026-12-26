const std = @import("std");
const cell = @import("../cell.zig");
const host = @import("../host.zig");
const replay = @import("../replay.zig");
const Screen = @import("../Screen.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// That both show the same and take what comes in the same way.
fn expectAlike(a: *const Screen, b: *const Screen) !void {
    try testing.expectEqual(a.columns, b.columns);
    try testing.expectEqual(a.rows, b.rows);
    try testing.expectEqual(a.on_alternate, b.on_alternate);
    try testing.expectEqual(a.history.count, b.history.count);
    for (0..a.lineCount()) |i| {
        try testing.expectEqualSlices(cell.Cell, a.line(i), b.line(i));
        testing.expectEqual(a.wrapped(i), b.wrapped(i)) catch |err| {
            std.debug.print("line {d}\n", .{i});
            return err;
        };
    }
    try testing.expectEqual(a.cursor, b.cursor);
    try testing.expectEqual(a.modes, b.modes);
    try testing.expectEqual(host.pen(a), host.pen(b));
    try testing.expectEqualStrings(a.title(), b.title());
}

/// `text` to a screen, a snapshot of it to another, then `after` to the
/// first, which the other follows.
fn check(columns: u16, rows: u16, text: []const u8, after: []const []const u8) !void {
    var a: Screen = try .init(gpa, columns, rows, 50);
    defer a.deinit();
    a.feed(text);
    var twin: Screen = try .init(gpa, columns, rows, 50);
    defer twin.deinit();
    twin.feed(text);
    // another size, and something on it
    var b: Screen = try .init(gpa, 7, 3, 50);
    defer b.deinit();
    b.feed("old\r\nold\r\nold\r\nold\x1b[31m\x1b[?1h");
    var rec: replay.Recorder = .{ .gpa = gpa };
    defer rec.deinit();
    try replay.snapshot(gpa, &a, 50, &rec);
    // looking at it changes nothing
    try expectAlike(&twin, &a);
    try replay.apply(&b, rec.bytes.items);
    try expectAlike(&a, &b);
    rec.clear();
    a.effects.follower = rec.follower();
    for (after) |t| {
        a.feed(t);
        twin.feed(t);
    }
    try replay.apply(&b, rec.bytes.items);
    try expectAlike(&twin, &a);
    try expectAlike(&a, &b);
}

test "vt replay: text, colors, wide characters, marks and links with a history" {
    try check(10, 4, "plain\r\n\x1b[1;31mred\x1b[m \x1b[44mblue  \x1b[m\r\nlong line that wraps twice\r\n漢字漢字漢字\r\ne\u{301} \u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\r\n\x1b]8;;http://a.b/\x1b\\link\x1b]8;;\x1b\\ end\r\n\r\nx\r\n", &.{ "more\r\n", "\x1b[2Aup", "\x1b[41m\x1b[K" });
}

test "vt replay: blank rows under the cursor stay under it" {
    try check(10, 5, "1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n\x1b[2J\x1b[H$ ", &.{"ls\r\n"});
    try check(10, 5, "", &.{"a"});
}

test "vt replay: a wrap that waits, the modes, the region, the tab stops and the pen" {
    try check(5, 4, "abcde", &.{"f"});
    try check(12, 6, "a\r\nb\r\nc\r\nd\x1b[2;4r\x1b[?6h\x1b[2;3H\x1b[3g\x1b[6G\x1bH\x1b[H\x1b[1;38;2;1;2;3m\x1b[?1h\x1b[?2004h\x1b[?1000;1006h\x1b[?25l\x1b[6 q", &.{ "\tx\r\n\n\n\ny", "\x1b[?6l\x1b[r\x1b[?25h" });
    try check(12, 3, "row one\r\nrow two\x1b[4h\x1b[?7l\x1b[1;1H", &.{"in"});
    try check(12, 3, "\x1b(0lqk\x1b[>1u", &.{ "x", "\x1b(Bx", "\x1b[<u" });
}

test "vt replay: the main screen is there under an alternate one" {
    for ([_][2][]const u8{ .{ "\x1b[?1049h", "\x1b[?1049l" }, .{ "\x1b[?1047h", "\x1b[?1047l" }, .{ "\x1b[?47h", "\x1b[?47l" } }) |m| {
        const text = try std.mem.concat(gpa, u8, &.{ "1\r\n2\r\n3\r\n4\r\n5\r\n\x1b[32m$ vim", m[0], "\x1b[H\x1b[m\x1b[Kedit\x1b[4;1H\x1b[7mstatus\x1b[m\x1b[2;5H\x1b[1m" });
        defer gpa.free(text);
        try check(10, 4, text, &.{ "typed", m[1], "\r\nback" });
    }
}

test "vt replay: what a console's host does, a title, sizes and a reset are followed" {
    var a: Screen = try .init(gpa, 8, 3, 20);
    defer a.deinit();
    var b: Screen = try .init(gpa, 8, 3, 20);
    defer b.deinit();
    var rec: replay.Recorder = .{ .gpa = gpa };
    defer rec.deinit();
    a.effects.follower = rec.follower();
    host.set(&a, host.newline, true);
    host.set(&a, host.autowrap, false);
    host.put(&a, "one\ntwo, longer\n");
    a.refresh();
    host.setCursor(&a, 3, 1);
    host.send(&a, "\x1b[2;3r\x1b[?6h");
    host.setCursor(&a, 2, 0);
    a.feed("Z");
    host.setTitle(&a, "a title");
    try a.resize(12, 4);
    try replay.apply(&b, rec.bytes.items);
    try expectAlike(&a, &b);
    a.reset();
    a.feed("x\ny");
    rec.clear();
    try replay.snapshot(gpa, &a, 20, &rec);
    try replay.apply(&b, rec.bytes.items);
    try expectAlike(&a, &b);
    // the modes a reset goes back to are the same
    rec.clear();
    a.feed("\x1bcp\nq");
    try replay.apply(&b, rec.bytes.items);
    try expectAlike(&a, &b);
}

test "vt replay: half a sequence is no time for a snapshot; past the limit all is lost" {
    var a: Screen = try .init(gpa, 8, 3, 20);
    defer a.deinit();
    var rec: replay.Recorder = .{ .gpa = gpa, .limit = 60 };
    defer rec.deinit();
    a.feed("\x1b[3");
    try testing.expectError(error.HalfSequence, replay.snapshot(gpa, &a, 20, &rec));
    try testing.expectEqual(0, rec.bytes.items.len);
    a.effects.follower = rec.follower();
    a.feed("1mred");
    // one text of two
    a.feed("der");
    try testing.expectEqual(5 + 8, rec.bytes.items.len);
    a.feed(&@as([60]u8, @splat(0x61)));
    try testing.expect(rec.lost);
    try testing.expectEqual(0, rec.bytes.items.len);
    try testing.expectError(error.BadOperation, replay.apply(&a, "\x01\x05\x00\x00\x00ab"));
    try testing.expectError(error.BadOperation, replay.apply(&a, "\x63\x00\x00\x00\x00"));
}

test "vt replay: what a program that ended leaves to be read" {
    var a: Screen = try .init(gpa, 10, 4, 50);
    defer a.deinit();
    a.feed("one\r\ntwo\r\n\x1b[31mthree, that wraps\x1b[m\r\nfour\x1b[?2004h\r\n\r\n");
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try replay.remains(&a, 2, &out.writer);
    var b: Screen = try .init(gpa, 10, 4, 50);
    defer b.deinit();
    b.feed(out.written());
    try testing.expect(!b.modes.bracketed_paste);
    try testing.expectEqual(1, b.history.count);
    // the first line went, and what comes next goes under the last
    try testing.expectEqualSlices(cell.Cell, a.line(1), b.line(0));
    try testing.expectEqualSlices(cell.Cell, a.line(4), b.line(3));
    try testing.expect(b.wrapped(1));
    try testing.expectEqual(0, b.cursor.column);
    try testing.expectEqual(3, b.cursor.row);
    out.clearRetainingCapacity();
    a.feed("\x1b[?1049h");
    try replay.remains(&a, 2, &out.writer);
    try testing.expectEqualStrings("", out.written());
}
