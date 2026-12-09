//! The steps of a job that workers share: each claims the next step to do
//! and waits until the steps it needs are done. The packed blocks a threaded
//! `trmm` or `trsm` shares (#1435).

const std = @import("std");
const pool = @import("pool.zig");
const spin_limit = @import("team.zig").spin_limit;

/// Workers do steps with no wait between claim and finish, so a waiter only
/// spins and yields: a sleep could move a fiber off the thread whose FP
/// state it holds.
pub const Progress = struct {
    /// Steps claimed.
    next: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),
    /// Steps done.
    done: std.atomic.Value(u32) = .init(0),

    /// The next step, now this worker's.
    pub fn claim(p: *Progress) u32 {
        return p.next.fetchAdd(1, .monotonic);
    }

    /// One claimed step done, in any order.
    pub fn finish(p: *Progress) void {
        _ = p.done.fetchAdd(1, .release);
    }

    /// The first `n` steps done, by a worker that claimed them all.
    pub fn publish(p: *Progress, n: u32) void {
        p.done.store(n, .release);
    }

    /// Waits until `n` steps are done.
    pub fn waitFor(p: *Progress, n: u32) void {
        var spins: u32 = 0;
        while (p.done.load(.acquire) < n) {
            std.atomic.spinLoopHint();
            spins += 1;
            if (spins < spin_limit) continue;
            spins = 0;
            if (comptime pool.built) std.Thread.yield() catch {};
        }
    }
};
