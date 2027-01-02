const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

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

/// Where row `row`, column `column` of `snap` is in `b` now.
fn followed(snap: *const Snapshot, b: *const Buffer, row: u64, column: u64) !Buffer.Point {
    var now = try Snapshot.take(testing.allocator, b);
    defer now.deinit(testing.allocator);
    return b.pointOf(snap.follow(&now, snap.offsetOf(b, .{ .row = row, .column = column })));
}

test "text: a snapshot's places followed through edits" {
    var b = try Buffer.initText(testing.allocator, "one\ntwo words\nthree\n");
    defer b.deinit();
    var opened = try Snapshot.original(testing.allocator, &b);
    defer opened.deinit(testing.allocator);
    try testing.expectEqual(8, opened.offsetOf(&b, .{ .row = 1, .column = 4 }));
    try testing.expectEqual(13, opened.offsetOf(&b, .{ .row = 1, .column = 90 }));
    try testing.expectEqual(b.len(), opened.offsetOf(&b, .{ .row = 9, .column = 0 }));
    try testing.expectEqual(Buffer.Point{ .row = 1, .column = 4 }, try followed(&opened, &b, 1, 4));

    // a line above, and text before it on its line
    try b.replace(.{ .min = 0, .max = 0 }, "zero\n");
    b.closeStep();
    try b.replace(.{ .min = 9, .max = 9 }, "  ");
    b.closeStep();
    try testing.expectEqual(Buffer.Point{ .row = 2, .column = 6 }, try followed(&opened, &b, 1, 4));

    // places in a snapshot of several pieces, and its copy
    var taken = try Snapshot.take(testing.allocator, &b);
    defer taken.deinit(testing.allocator);
    var middle = try taken.dupe(testing.allocator);
    defer middle.deinit(testing.allocator);
    try testing.expectEqual(b.offsetOf(.{ .row = 2, .column = 6 }), middle.offsetOf(&b, .{ .row = 2, .column = 6 }));
    try testing.expectEqual(b.offsetOf(.{ .row = 3, .column = 1 }), middle.offsetOf(&b, .{ .row = 3, .column = 1 }));

    // the row and byte of a place in it, as the buffer has them
    for (0..@intCast(b.len() + 1)) |i| {
        try testing.expectEqual(b.pointOf(i).row, taken.rowOf(&b, i));
        try testing.expectEqual(if (i == b.len()) null else b.byteAt(i), taken.byteAt(&b, i));
    }
    try testing.expectEqual(1, opened.rowOf(&b, 8));
    try testing.expectEqual('w', opened.byteAt(&b, 8));

    // its line taken out: where it was; the undo brings it back
    try b.replace(.{ .min = b.lineStart(2), .max = b.lineStart(3) }, "");
    b.closeStep();
    try testing.expectEqual(Buffer.Point{ .row = 2, .column = 0 }, try followed(&opened, &b, 1, 4));
    try testing.expectEqual(Buffer.Point{ .row = 2, .column = 0 }, try followed(&middle, &b, 2, 6));
    try testing.expect(try b.undo());
    try testing.expectEqual(Buffer.Point{ .row = 2, .column = 6 }, try followed(&opened, &b, 1, 4));

    // everything taken out
    try b.replace(.{ .min = 0, .max = b.len() }, "");
    try testing.expectEqual(Buffer.Point{}, try followed(&opened, &b, 1, 4));
}
