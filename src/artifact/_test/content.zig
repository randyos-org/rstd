const std = @import("std");
const content = @import("../content.zig");

const testing = std.testing;
const Key = content.Key;

test "artifact: content keys match on root and ID" {
    const k: Key = .make(.{ .u64 = .{7} }, .make(1, 2));
    try testing.expect(k.eql(.make(.{ .u64 = .{7} }, .make(1, 2))));
    try testing.expect(!k.eql(.make(.{ .u64 = .{8} }, .make(1, 2))));
    try testing.expect(!k.eql(.make(.{ .u64 = .{7} }, .make(1, 3))));
    try testing.expect(content.Id.make(4, 5).eql(.make(4, 5)));
}

test "artifact: equal content keys have the same bytes" {
    const a: Key = .make(.{ .u64 = .{7} }, .make(1, 2));
    const b: Key = .make(.{ .u64 = .{7} }, .make(1, 2));
    try testing.expectEqual(@as(usize, 32), a.bytes().len);
    try testing.expectEqualSlices(u8, a.bytes(), b.bytes());
}
