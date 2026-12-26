//! Waiting on a network token: the UEFI `Io` runs one task, so a wait polls
//! the protocol until the token's event signals or the deadline passes.

const std = @import("std");
const state = @import("../state.zig");
const time = @import("../time.zig");

const Io = std.Io;
const uefi = std.os.uefi;

/// The clock's nanoseconds a wait ends at (`now`); null waits for ever.
pub const Deadline = ?u64;

/// What this file has stalled for, the clock while the tick timer is off
/// (`time.init` not run, as in the test runner).
var stalled_ns: u64 = 0;

fn now() u64 {
    const t = time.getElapsedNanoseconds();
    return if (t == std.math.maxInt(u64)) stalled_ns else t;
}

/// Stalls `us` microseconds.
pub fn stall(us: u32) void {
    const bs = state.bootServices() orelse return;
    bs.stall(us) catch {};
    stalled_ns +|= @as(u64, us) * std.time.ns_per_us;
}

pub fn deadline(timeout: Io.Timeout) Deadline {
    const start = now();
    const left: i96 = switch (timeout) {
        .none => return null,
        .duration => |d| d.raw.nanoseconds,
        .deadline => |ts| ts.raw.nanoseconds - time.now(null, ts.clock).nanoseconds,
    };
    return start +| std.math.lossyCast(u64, @max(left, 0));
}

/// `ms` from now.
pub fn after(ms: u32) Deadline {
    return now() +| @as(u64, ms) * std.time.ns_per_ms;
}

pub fn passed(end: Deadline) bool {
    const e = end orelse return false;
    return now() >= e;
}

/// Polls `proto` until `event` signals (`Timeout` once `end` passes); the
/// caller cancels the token then.
pub fn event(proto: anytype, ev: uefi.Event, end: Deadline) error{ Timeout, NetworkDown }!void {
    const bs = state.bootServices() orelse return error.NetworkDown;
    while (true) {
        proto.poll() catch {};
        if (bs.checkEvent(ev) catch return error.NetworkDown) return;
        if (passed(end)) return error.Timeout;
        stall(50);
    }
}

/// `event` with no deadline.
pub fn forever(proto: anytype, ev: uefi.Event) error{NetworkDown}!void {
    event(proto, ev, null) catch return error.NetworkDown;
}

/// An event a token signals, for `event` to check.
pub fn create() error{SystemResources}!uefi.Event {
    const bs = state.bootServices() orelse return error.SystemResources;
    return bs.createEvent(.{}, .{}) catch error.SystemResources;
}

pub fn destroy(ev: uefi.Event) void {
    const bs = state.bootServices() orelse return;
    bs.closeEvent(ev) catch {};
}
