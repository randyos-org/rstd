//! Two fallible tasks at once, as faer v0.24.4's `join_raw`
//! (`faer/src/utils/mod.rs`): the first on the caller, the second on a
//! `threading.team` worker if one starts, else after the first on the
//! caller. A divide and conquer's halves (`bidiag_halves.zig`,
//! `tridiag_evd.zig`); each task's scratch is the caller's business.

const std = @import("std");
const threading = @import("../blas/threading/__root__.zig");

const Io = std.Io;

/// `f(ctx, io, 0)` and `f(ctx, io, 1)` at once; returns once both end. A
/// task's error but `Canceled` waits in a slot of its own, and the first
/// task's wins, as faer's `r1?; r2?`; `Canceled` ends the team.
pub fn both(io: Io, comptime E: type, ctx: anytype, comptime f: fn (@TypeOf(ctx), Io, usize) E!void) E!void {
    var job: Job(E, @TypeOf(ctx), f) = .{ .ctx = ctx };
    try threading.team(io, &job, 2);
    for (job.errs) |e| if (e) |x| return x;
}

/// The two tasks' shares of `want` workers (at least 2), the first taking
/// the odd one. faer's `join_raw` gives each `want - want / 2`; here they
/// add up to `want`, as a level-3 team worker preempted by a thread past
/// the cores stalls its barriers (#1082).
pub fn split(want: u32) [2]u32 {
    return .{ want - want / 2, want / 2 };
}

fn Job(comptime E: type, comptime Ctx: type, comptime f: fn (Ctx, Io, usize) E!void) type {
    return struct {
        const Self = @This();

        ctx: Ctx,
        errs: [2]?E = .{ null, null },
        started: u32 = 1,

        /// `team`'s plan: both tasks when a worker started, else the caller
        /// runs them in turn.
        pub fn plan(s: *Self, started: u32) u32 {
            s.started = started;
            return started;
        }

        pub fn work(s: *Self, io: Io, i: u32, lent: ?*threading.Lent) Io.Cancelable!void {
            _ = lent;
            try s.one(io, i);
            if (s.started == 1) try s.one(io, 1);
        }

        fn one(s: *Self, io: Io, i: usize) Io.Cancelable!void {
            f(s.ctx, io, i) catch |e| {
                if (e == error.Canceled) return error.Canceled;
                s.errs[i] = e;
            };
        }
    };
}
