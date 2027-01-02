//! Tests: the lines a screen keeps read across its changes are those a
//! screen given the same output and sizes reads afresh.

const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Cell = @import("../cell.zig").Cell;

const testing = std.testing;
const gpa = testing.allocator;

const Step = union(enum) { feed: []const u8, resize: [2]u16 };

const steps = [_]Step{
    .{ .feed = "one\r\ntwo\r\n" },
    .{ .feed = "\x1b[2;3Hxx" },
    .{ .feed = "three\r\nfour\r\nfive\r\nsix\r\n" },
    .{ .feed = "\x1b[31mred\x1b[0m \x1b[1;1H\x1b[2K" },
    .{ .feed = "\x1b[?1049halt\r\nscreen" },
    .{ .feed = "\x1b[?1049l" },
    .{ .resize = .{ 6, 3 } },
    .{ .feed = "a long line that wraps\r\n" },
    .{ .feed = "\x1b[2;4r\x1b[4;1H\n\n\x1b[r" },
    .{ .resize = .{ 10, 5 } },
    .{ .feed = "1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9\r\n10\r\n11\r\n12\r\n" },
    .{ .feed = "13\r\n14\r\n15\r\n16\r\n17\r\n18\r\n19\r\n20\r\n21\r\n22\r\n" },
    .{ .feed = "\x1b[3J" },
    .{ .feed = "\x1bM\x1bM\x1b[1;1Htop" },
    .{ .feed = "\x1bc" },
    .{ .feed = "after\r\n" },
};

fn apply(s: *Screen, st: Step) !void {
    switch (st) {
        .feed => |b| s.feed(b),
        .resize => |sz| try s.resize(sz[0], sz[1]),
    }
}

fn readAll(s: *const Screen) void {
    for (0..s.lineCount()) |i| _ = s.line(i);
}

test "vt lines: those kept across changes are those read afresh" {
    var s = try Screen.init(gpa, 10, 4, 8);
    defer s.deinit();
    readAll(&s);
    for (steps, 0..) |st, n| {
        try apply(&s, st);
        var fresh = try Screen.init(gpa, 10, 4, 8);
        defer fresh.deinit();
        for (steps[0 .. n + 1]) |f| try apply(&fresh, f);
        try testing.expectEqual(fresh.lineCount(), s.lineCount());
        for (0..s.lineCount()) |i| {
            const got = s.line(i);
            const want = fresh.line(i);
            try testing.expectEqual(want.len, got.len);
            for (want, got) |w, g| try testing.expect(std.meta.eql(w, g));
        }
    }
}
