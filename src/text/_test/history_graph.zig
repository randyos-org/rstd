//! Tests: a history's tree laid out in lanes, the newest state first.

const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const Cell = text.history_graph.Cell;

fn append(buf: *Buffer, s: []const u8) !void {
    try buf.replace(.{ .min = buf.len(), .max = buf.len() }, s);
}

test "text history graph: a branch has a lane of its own that joins its parent" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    try append(&b, "a"); // 1
    try append(&b, "b"); // 2
    _ = try b.undo();
    try append(&b, "c"); // 3, a child of 1
    try append(&b, "d"); // 4
    const rows = try text.history_graph.rows(arena.allocator(), &b.history);
    try testing.expectEqual(@as(usize, 5), rows.len);
    const want = [_]struct { seq: u64, cells: []const Cell }{
        .{ .seq = 4, .cells = &.{.node} },
        .{ .seq = 3, .cells = &.{.node} },
        .{ .seq = 2, .cells = &.{ .line, .node } },
        .{ .seq = 1, .cells = &.{ .node, .join } },
        .{ .seq = 0, .cells = &.{ .node, .empty } },
    };
    for (rows, want) |r, w| {
        try testing.expectEqual(w.seq, r.seq);
        try testing.expectEqualSlices(Cell, w.cells, r.cells);
    }
}

test "text history graph: a lane freed is taken again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    // three children of the text as read: 1, 2 and 3
    for ([_][]const u8{ "a", "b", "c" }) |s| {
        try append(&b, s);
        _ = try b.undo();
    }
    const rows = try text.history_graph.rows(arena.allocator(), &b.history);
    try testing.expectEqual(@as(usize, 0), rows[0].lane);
    try testing.expectEqual(@as(usize, 1), rows[1].lane);
    try testing.expectEqual(@as(usize, 2), rows[2].lane);
    try testing.expectEqualSlices(Cell, &.{ .node, .join, .join }, rows[3].cells);
}

test "text history graph: a tree given by its parents is laid out as a history" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    try append(&b, "a"); // 1
    try append(&b, "b"); // 2
    _ = try b.undo();
    try append(&b, "c"); // 3, a child of 1
    const by_history = try text.history_graph.rows(arena.allocator(), &b.history);
    const by_parents = try text.history_graph.rowsOf(arena.allocator(), &.{ 0, 1, 1 });
    try testing.expectEqual(by_history.len, by_parents.len);
    for (by_history, by_parents) |h, p| {
        try testing.expectEqual(h.seq, p.seq);
        try testing.expectEqual(h.lane, p.lane);
        try testing.expectEqualSlices(Cell, h.cells, p.cells);
    }
}
