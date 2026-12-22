const std = @import("std");
const text = @import("../__root__.zig");

const testing = std.testing;
const Buffer = text.Buffer;
const Snapshot = text.Snapshot;
const LineState = Snapshot.LineState;

fn states(snap: *const Snapshot, b: *const Buffer) ![]LineState {
    const out = try testing.allocator.alloc(LineState, @intCast(b.lineCount()));
    snap.lineStates(b, 0, out);
    return out;
}

fn expectStates(snap: *const Snapshot, b: *const Buffer, want: []const LineState) !void {
    const got = try states(snap, b);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(LineState, want, got);
}

const same: LineState = .{};
const changed: LineState = .{ .changed = true };
const deleted: LineState = .{ .deleted_above = true };

test "text: lines changed since a snapshot, and lines taken out" {
    var b = try Buffer.initText(testing.allocator, "a\nb\nc\nd\n");
    defer b.deinit();
    var opened = try Snapshot.original(testing.allocator, &b);
    defer opened.deinit(testing.allocator);
    try expectStates(&opened, &b, &.{ same, same, same, same, same });

    // a letter typed in line b, and line c taken out
    try b.replace(.{ .min = 3, .max = 3 }, "x");
    try b.replace(.{ .min = 5, .max = 7 }, "");
    try expectStates(&opened, &b, &.{ same, changed, deleted, same });

    // saved: nothing differs from the save; undone back: line b again as it was
    var saved = try Snapshot.take(testing.allocator, &b);
    defer saved.deinit(testing.allocator);
    try expectStates(&saved, &b, &.{ same, same, same, same });
    try testing.expect(try b.undo());
    try expectStates(&opened, &b, &.{ same, changed, same, same, same });
    try expectStates(&saved, &b, &.{ same, same, changed, same, same });
    try testing.expect(try b.undo());
    try expectStates(&opened, &b, &.{ same, same, same, same, same });
}

test "text: a new line, and lines taken out at the ends" {
    var b = try Buffer.initText(testing.allocator, "a\nb\nc");
    defer b.deinit();
    var opened = try Snapshot.original(testing.allocator, &b);
    defer opened.deinit(testing.allocator);
    // Return at the end of line a marks it and the new line
    try b.replace(.{ .min = 1, .max = 1 }, "\n");
    try expectStates(&opened, &b, &.{ changed, changed, same, same });
    try testing.expect(try b.undo());
    // the first line taken out
    try b.replace(.{ .min = 0, .max = 2 }, "");
    try expectStates(&opened, &b, &.{ deleted, same });
    try testing.expect(try b.undo());
    // the last line taken out, with the ending before it
    try b.replace(.{ .min = 3, .max = 5 }, "");
    try expectStates(&opened, &b, &.{ same, .{ .deleted_below = true } });
    // everything taken out
    try b.replace(.{ .min = 0, .max = b.len() }, "");
    try expectStates(&opened, &b, &.{deleted});
}
