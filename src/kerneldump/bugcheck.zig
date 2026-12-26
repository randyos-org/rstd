//! A bug check: why Windows stopped the machine.

const std = @import("std");
const names = @import("bugcheck_names.zig");

const Allocator = std.mem.Allocator;

/// Its number and what it says of it.
pub const BugCheck = struct {
    code: u32,
    parameters: [4]u64,

    /// What a debugger says of it, in `arena`; empty for none. Nothing of
    /// whether the machine stopped: the attribute for that is set in small
    /// dumps that a debugger wrote of any machine.
    pub fn text(b: *const BugCheck, arena: Allocator) Allocator.Error![]const u8 {
        if (b.code == 0) return "";
        const n = name(b.code);
        const p = &b.parameters;
        return arena.print("Bug check 0x{x}{s}{s}{s} with 0x{x}, 0x{x}, 0x{x}, 0x{x}", .{
            b.code, if (n.len != 0) " (" else "", n, if (n.len != 0) ")" else "", p[0], p[1], p[2], p[3],
        });
    }
};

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

test "kerneldump: what is said of a bug check" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: BugCheck = .{ .code = 0xd1, .parameters = .{ 0x10, 2, 0, 0xffff_f801_2345_6789 } };
    try std.testing.expectEqualStrings("Bug check 0xd1 (DRIVER_IRQL_NOT_LESS_OR_EQUAL) with 0x10, 0x2, 0x0, 0xfffff80123456789", try b.text(a));
    b = .{ .code = 0xdead, .parameters = @splat(0) };
    try std.testing.expectEqualStrings("Bug check 0xdead with 0x0, 0x0, 0x0, 0x0", try b.text(a));
    b.code = 0;
    try std.testing.expectEqualStrings("", try b.text(a));
}
