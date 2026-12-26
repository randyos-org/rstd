//! A bug check: why Windows stopped the machine.

const std = @import("std");
const names = @import("bugcheck_names.zig");

/// Its number and what it says of it.
pub const BugCheck = struct {
    code: u32,
    parameters: [4]u64,
};

/// `LIVE_SYSTEM_DUMP`, of a dump that was asked for.
pub const live_system_dump = 0x161;

/// The name of the bug check `code` in `bugcodes.h`, empty where it has none.
pub fn name(code: u32) []const u8 {
    const i = std.sort.partitionPoint(names.Entry, &names.entries, code, struct {
        fn before(c: u32, e: names.Entry) bool {
            return e.code < c;
        }
    }.before);
    return if (i < names.entries.len and names.entries[i].code == code) names.entries[i].name else "";
}

test "kerneldump: bug checks have their names" {
    for (names.entries[0 .. names.entries.len - 1], names.entries[1..]) |a, b| try std.testing.expect(a.code < b.code);
    try std.testing.expectEqualStrings("DRIVER_IRQL_NOT_LESS_OR_EQUAL", name(0xd1));
    try std.testing.expectEqualStrings("APC_INDEX_MISMATCH", name(1));
    try std.testing.expectEqualStrings("SYSTEM_THREAD_EXCEPTION_NOT_HANDLED_M", name(0x1000_007e));
    try std.testing.expectEqualStrings("", name(0));
    try std.testing.expectEqualStrings("", name(0xffff_ffff));
}
