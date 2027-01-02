//! Tests: fuzzy matching of a needle's parts in a string.

const std = @import("std");
const rstd = @import("rstd");
const draw = rstd.rgl.drawlist;

const testing = std.testing;
const fuzzy = draw.fuzzy;

test "fuzzy: each part where it is first found, any case" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const m = try fuzzy.find(a, "panel SPLIT", "Split Panel Right");
    try testing.expect(m.all());
    try testing.expectEqual(@as(u64, 2), m.needle_part_count);
    try testing.expectEqualSlices(draw.RangeU64, &.{ .{ .min = 6, .max = 11 }, .{ .min = 0, .max = 5 } }, m.ranges);
    try testing.expectEqual(@as(u64, 10), m.total_dim);
}

test "fuzzy: a part repeated takes the next place; a part not found is missing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const twice = try fuzzy.find(a, "ab ab", "ab xx ab");
    try testing.expectEqualSlices(draw.RangeU64, &.{ .{ .min = 0, .max = 2 }, .{ .min = 6, .max = 8 } }, twice.ranges);
    const missing = try fuzzy.find(a, "tab zzz", "Close Tab");
    try testing.expect(!missing.all());
    try testing.expectEqual(@as(usize, 1), missing.ranges.len);
}

test "fuzzy: slashes either way match; spaces alone are no parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const m = try fuzzy.find(a, "src/ui", "C:\\src\\ui\\core");
    try testing.expect(m.all());
    try testing.expectEqual(@as(u64, 3), m.ranges[0].min);
    const empty = try fuzzy.find(a, "   ", "anything");
    try testing.expectEqual(@as(u64, 0), empty.needle_part_count);
    try testing.expect(empty.all());
}
