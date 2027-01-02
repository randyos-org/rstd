//! Tests: a buffer written as data and made from it again is the same
//! buffer: its text, every state of its undo tree, its selections and what
//! was saved; data that stands for no buffer is refused.

const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const gpa = testing.allocator;
const Buffer = text.Buffer;
const Saved = text.Saved;

/// `buf` written as ZON and read again.
fn again(buf: *const Buffer) !Buffer {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const saved = try Saved.take(arena, buf);
    var out: std.Io.Writer.Allocating = .init(arena);
    try std.zon.stringify.serialize(saved, .{ .whitespace = false, .emit_default_optional_fields = false }, &out.writer);
    const source = try arena.dupeSentinel(u8, out.written(), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const read = try std.zon.parse.fromSlice(Saved, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = &diagnostics });
    return read.make(gpa);
}

fn expectSame(a: *Buffer, b: *Buffer) !void {
    const x = try a.slice(gpa, .{ .max = a.len() });
    defer gpa.free(x);
    const y = try b.slice(gpa, .{ .max = b.len() });
    defer gpa.free(y);
    try testing.expectEqualStrings(x, y);
    try testing.expectEqual(a.lineCount(), b.lineCount());
    for (0..@intCast(a.lineCount())) |row| try testing.expectEqual(a.lineRange(row), b.lineRange(row));
    try testing.expectEqualSlices(text.Selection, a.selections.items, b.selections.items);
    try testing.expectEqual(a.primary, b.primary);
    try testing.expectEqual(a.history.currentId(), b.history.currentId());
    try testing.expectEqual(a.isModified(), b.isModified());
}

fn put(buf: *Buffer, at: u64, take_out: u64, s: []const u8) !void {
    try buf.replace(.{ .min = at, .max = at + take_out }, s);
}

test "text saved: every state of the undo tree is there again" {
    var a = try Buffer.initText(gpa, "one\ntwo\nthree\n");
    defer a.deinit();
    try put(&a, 4, 3, "2\n2"); // 1
    try put(&a, 0, 0, "zero\n"); // 2
    a.markSaved();
    try testing.expect(try a.undo());
    try put(&a, 1, 6, ""); // 3, beside 2
    // two replacements in one step, with two cursors after it
    try a.edit(&.{
        .{ .range = .{ .min = 0, .max = 1 }, .text = "A\n" },
        .{ .range = .{ .min = 3, .max = 4 }, .text = "B" },
    }, &.{ .at(2), .{ .cursor = 5, .mark = 4, .goal = 7 } }, 1, .other); // 4
    try testing.expect(try a.goTo(2));
    try testing.expect(try a.undo());

    var b = try again(&a);
    defer b.deinit();
    try expectSame(&a, &b);
    try testing.expectEqual(a.version, b.version);
    for (0..5) |from| for (0..5) |to| {
        _ = try a.goTo(from);
        _ = try b.goTo(from);
        try testing.expectEqual(try a.goTo(to), try b.goTo(to));
        try expectSame(&a, &b);
    };
    // the branch redo takes, and edits from there on
    _ = try a.goTo(1);
    _ = try b.goTo(1);
    try testing.expectEqual(try a.redo(), try b.redo());
    try put(&a, 2, 1, "new\n");
    try put(&b, 2, 1, "new\n");
    try expectSame(&a, &b);
}

test "text saved: typing goes on in the open step" {
    var a = try Buffer.initText(gpa, "");
    defer a.deinit();
    try a.edit(&.{.{ .range = .{ .min = 0, .max = 0 }, .text = "a" }}, &.{.at(1)}, 0, .typing);
    var b = try again(&a);
    defer b.deinit();
    try b.edit(&.{.{ .range = .{ .min = 1, .max = 1 }, .text = "b" }}, &.{.at(2)}, 0, .typing);
    try testing.expectEqual(@as(u64, 1), b.history.last());
    try testing.expect(try b.undo());
    try testing.expectEqual(@as(u64, 0), b.len());
}

test "text saved: bytes that are no text, and the file's format" {
    var bytes: [256]u8 = undefined;
    for (&bytes, 0..) |*c, i| c.* = @intCast(i);
    var a = try Buffer.initText(gpa, &bytes);
    defer a.deinit();
    try put(&a, 9, 100, "\u{20ac}\r\n\xff\x00");
    a.format = .{ .encoding = .utf16le, .line_ending = .crlf };
    var b = try again(&a);
    defer b.deinit();
    try expectSame(&a, &b);
    try testing.expectEqual(a.format, b.format);
}

test "text saved: a snapshot tells the same lines changed" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var a = try Buffer.initText(gpa, "a\nb\nc\nd\n");
    defer a.deinit();
    try put(&a, 0, 1, "A");
    var was = try text.Snapshot.take(gpa, &a);
    defer was.deinit(gpa);
    try put(&a, 4, 1, "C");
    try put(&a, 2, 2, "");
    var b = try again(&a);
    defer b.deinit();
    var same = try Saved.makeSnapshot(gpa, &b, try Saved.takeSnapshot(arena, &was));
    defer same.deinit(gpa);
    var want: [4]text.Snapshot.LineState = undefined;
    var got: [4]text.Snapshot.LineState = undefined;
    was.lineStates(&a, 0, &want);
    same.lineStates(&b, 0, &got);
    try testing.expectEqualSlices(text.Snapshot.LineState, &want, &got);
    try testing.expect(got[1].changed);
    try testing.expectError(error.BadSaved, Saved.makeSnapshot(gpa, &b, &.{.{ .start = 1, .len = 99 }}));
}

test "text saved: data that stands for no buffer is refused" {
    const Step = Saved.Step;
    const in: Saved.Record = .{ .at = 0, .in_len = 1 };
    const bad = [_]Saved{
        .{ .original = "ab", .pieces = &.{.{ .start = 1, .len = 2 }} },
        .{ .original = "ab", .pieces = &.{.{ .start = std.math.maxInt(u64), .len = 2 }} },
        .{ .original = "ab", .pieces = &.{.{ .added = true, .len = 1 }} },
        // no such state
        .{ .current = 1 },
        .{ .saved_id = 1 },
        // a step from itself, or from a later one
        .{ .steps = &.{Step{ .parent = 1 }} },
        // a child that is not one
        .{ .steps = &.{ Step{}, Step{ .last_child = 1 } } },
        .{ .steps = &.{ Step{}, Step{ .parent = 1 } }, .root_child = 2 },
        // more taken out than the text has, undone or made again
        .{ .steps = &.{Step{ .records = &.{in} }}, .current = 1 },
        .{ .steps = &.{Step{ .records = &.{in} }} },
        .{ .steps = &.{Step{ .records = &.{.{ .out = &.{.{ .len = 1 }} }} }} },
    };
    for (bad) |s| try testing.expectError(error.BadSaved, s.make(gpa));

    // cursors outside the text are kept to it, and there is always one
    var b = try (Saved{ .original = "ab", .pieces = &.{.{ .len = 2 }}, .selections = &.{.at(9)} }).make(gpa);
    defer b.deinit();
    try testing.expectEqual(@as(u64, 2), b.primarySelection().cursor);
    var empty = try (Saved{}).make(gpa);
    defer empty.deinit();
    try testing.expectEqual(@as(usize, 1), empty.selections.items.len);
}

fn madeAndFreed(allocator: std.mem.Allocator, saved: *const Saved) !void {
    var b = try saved.make(allocator);
    b.deinit();
}

test "text saved: memory running out leaves nothing behind" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var a = try Buffer.initText(gpa, "one\ntwo\n");
    defer a.deinit();
    try put(&a, 0, 3, "1");
    try put(&a, 2, 3, "2\n");
    const saved = try Saved.take(arena_state.allocator(), &a);
    try testing.checkAllAllocationFailures(gpa, madeAndFreed, .{&saved});
}
