//! A test helper: the value at a path of members.

const std = @import("std");

/// The value at `path` in `v`.
pub fn member(v: ?std.json.Value, path: []const []const u8) !std.json.Value {
    var at = v orelse return error.TestMissingMember;
    for (path) |p| at = switch (at) {
        .object => |o| o.get(p) orelse return error.TestMissingMember,
        else => return error.TestMissingMember,
    };
    return at;
}
