//! Tests: `scratch_arena`.

const std = @import("std");
const scratch_arena = @import("../scratch_arena.zig");

const testing = std.testing;

/// Rounds of the QZ's pattern (a small allocation, then one past the node's
/// room, both freed in reverse) over `arena`; its capacity after each.
fn rounds(arena: *std.heap.ArenaAllocator, caps: []usize) !void {
    const al = arena.allocator();
    for (caps) |*c| {
        const a = try al.alloc(u8, 100);
        const b = try al.alloc(u8, 4096);
        al.free(b);
        al.free(a);
        c.* = arena.queryCapacity();
    }
}

test "scratch arena: a child that grows in place keeps the arena's frees (issue #1052)" {
    var backing: [1 << 15]u8 align(16) = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&backing);
    const child = fba.allocator();
    var arena = scratch_arena.init(&child);
    defer arena.deinit();
    var caps: [8]usize = undefined;
    try rounds(&arena, &caps);
    // the first round takes the room; the rest reuse it
    for (caps[1..]) |c| try testing.expectEqual(caps[0], c);
    try testing.expect(caps[0] < 3 * 4096);
}
