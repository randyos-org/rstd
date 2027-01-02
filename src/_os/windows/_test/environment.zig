const std = @import("std");
const rstd = @import("rstd");
const env = rstd.windows.environment;

const testing = std.testing;
const gpa = testing.allocator;

/// The block's strings, in UTF-8, in `arena`.
fn strings(arena: std.mem.Allocator, block: [:0]const u16) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u16, block, 0);
    while (it.next()) |s| {
        if (s.len == 0) break;
        try out.append(arena, try std.unicode.wtf16LeToWtf8Alloc(arena, s));
    }
    return out.items;
}

test "environment: variables added and replaced, sorted without case" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var base: std.process.Environ.Map = .init(gpa);
    defer base.deinit();
    try base.put("Path", "C:\\Windows");
    try base.put("=C:", "C:\\here");
    try base.put("zeta", "1");
    try base.put("ALPHA", "2");
    const block = try env.block(gpa, &base, &.{
        .{ .name = "PATH", .value = "D:\\tools" },
        .{ .name = "beta", .value = "\u{e9}t\u{e9}" },
        .{ .name = "Beta", .value = "last" },
    });
    defer gpa.free(block);
    const got = try strings(arena, block);
    const want = [_][]const u8{ "=C:=C:\\here", "ALPHA=2", "Beta=last", "PATH=D:\\tools", "zeta=1" };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
    // ended by two zeros
    try testing.expectEqual(@as(u16, 0), block[block.len - 1]);
    try testing.expectEqual(@as(u16, 0), block[block.len]);
}

test "environment: an empty block, and names refused" {
    var base: std.process.Environ.Map = .init(gpa);
    defer base.deinit();
    const block = try env.block(gpa, &base, &.{});
    defer gpa.free(block);
    try testing.expectEqual(@as(usize, 1), block.len);
    try testing.expectEqual(@as(u16, 0), block[0]);
    try testing.expectError(error.InvalidName, env.block(gpa, &base, &.{.{ .name = "", .value = "x" }}));
    try testing.expectError(error.InvalidName, env.block(gpa, &base, &.{.{ .name = "A=B", .value = "x" }}));
}

test "environment: order ignores case" {
    try testing.expectEqual(std.math.Order.eq, env.order("path", "PATH"));
    try testing.expectEqual(std.math.Order.lt, env.order("A", "b"));
    try testing.expectEqual(std.math.Order.lt, env.order("=C:", "A"));
    try testing.expectEqual(std.math.Order.lt, env.order("AB", "ABC"));
    // `_` sorts after the letters in upper case
    try testing.expectEqual(std.math.Order.gt, env.order("A_", "AZ"));
}
