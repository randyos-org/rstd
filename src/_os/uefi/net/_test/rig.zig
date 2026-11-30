//! What the UEFI network tests share.

const std = @import("std");
const sysinfo = @import("builtin");

const uefi = std.os.uefi;

/// The rigs' AAVMF drives the NIC but has no network stack (issue #1085).
pub fn skipWithoutStack() !void {
    if (sysinfo.target.cpu.arch == .aarch64) return error.SkipZigTest;
}

/// The handles with protocol `P`, freed by the caller; none is an error.
pub fn handles(bs: *uefi.tables.BootServices, comptime P: type) ![]uefi.Handle {
    return (try bs.locateHandleBuffer(.{ .by_protocol = &P.guid })) orelse {
        std.debug.print("no handle has {s}\n", .{@typeName(P)});
        return error.TestUnexpectedResult;
    };
}

/// Calls `poll` until `event` signals, up to `timeout_ms`.
pub fn waitPolling(bs: *uefi.tables.BootServices, event: uefi.Event, poll: anytype, timeout_ms: u32) !void {
    var waited: u32 = 0;
    while (waited <= timeout_ms) : (waited += 1) {
        try poll.poll();
        if (try bs.checkEvent(event)) return;
        try bs.stall(1000);
    }
    std.debug.print("no event in {d} ms\n", .{timeout_ms});
    return error.TestUnexpectedResult;
}
