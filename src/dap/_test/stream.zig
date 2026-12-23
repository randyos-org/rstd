//! Tests: messages framed as the protocol frames them and read back whole
//! from a stream split at every byte.

const std = @import("std");
const dap = @import("../__root__.zig");

const testing = std.testing;

test "dap stream: a stream split at any byte read whole" {
    const gpa = testing.allocator;
    var stream: std.ArrayList(u8) = .empty;
    defer stream.deinit(gpa);
    const bodies = [_][]u8{
        try dap.messages.event(gpa, 1, "initialized", null),
        try dap.messages.response(gpa, 2, 1, "threads", .{ .threads = &[_]struct { id: i64, name: []const u8 }{.{ .id = 1, .name = "main \u{e9}" }} }),
        try dap.messages.event(gpa, 3, "output", .{ .category = "stdout", .output = "a\r\n\r\nb" }),
    };
    defer for (bodies) |b| gpa.free(b);
    for (bodies) |b| {
        const f = try dap.base.frame(gpa, b);
        defer gpa.free(f);
        try stream.appendSlice(gpa, f);
    }
    const all = stream.items;
    for (1..all.len) |cut| {
        var r: dap.base.Reader = .{};
        defer r.deinit(gpa);
        var got: usize = 0;
        for ([_][]const u8{ all[0..cut], all[cut..] }) |piece| {
            try r.feed(gpa, piece);
            while (try r.next()) |body| : (got += 1) try testing.expectEqualStrings(bodies[got], body);
        }
        try testing.expectEqual(bodies.len, got);
    }
}
