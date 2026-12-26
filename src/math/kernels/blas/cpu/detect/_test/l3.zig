//! `detect/l3.zig`'s tests.

const std = @import("std");
const sysinfo = @import("builtin");
const l3 = @import("../l3.zig");

test "the L3 shift fits CPUID's 12-bit sharing count, and an unknown one puts every CPU on L3 0" {
    const s = l3.shift();
    switch (sysinfo.target.cpu.arch) {
        .x86_64, .x86 => if (s) |v| try std.testing.expect(v <= 12),
        else => try std.testing.expectEqual(@as(?u5, null), s),
    }
    try std.testing.expectEqual(@as(u32, 0), l3.here(null));
}
