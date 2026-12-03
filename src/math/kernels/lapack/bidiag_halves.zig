//! `divide_and_conquer`'s two halves at once, as faer v0.24.4's
//! `bidiag_svd.rs` runs them through `join_raw` (#780): the first on the
//! caller, the second on a team worker if one starts. Each half takes its
//! scratch from a block of its own, cut before either starts (faer splits
//! its `MemStack`), and past it the caller's allocator through `Locked`.
//! Each half computes what it computes serially, and level 3 gives the same
//! bits for any worker count, so the result does not depend on the split.

const std = @import("std");
const threading = @import("../blas/threading.zig");
const ops = @import("ops.zig");
const bsvd = @import("bidiag_svd.zig");
const Locked = @import("Locked.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;

/// One half's arguments to `bidiag_svd.zig`'s recursion.
pub fn Half(comptime F: type) type {
    return struct {
        diag: []F,
        subdiag: []F,
        u: bsvd.MatU(F),
        v: ?Mat(F),
    };
}

/// Both halves, on `want` workers: faer's `join_raw` gives each half
/// `want - want / 2`; here they share `want` (the first takes the odd one),
/// as a level-3 team worker preempted by a thread past the cores stalls
/// its barriers (#1082). The first error wins, the first half's before the
/// second's, as faer's `r1?; r2?`.
pub fn both(al: Allocator, io: Io, comptime F: type, halves: [2]Half(F), threshold: usize, want: u32) bsvd.Error!void {
    var bytes: [2]usize = undefined;
    for (halves, &bytes) |h, *b| b.* = std.mem.alignForward(usize, bsvd.blockBytes(F, h.diag.len + 1), 64);
    // without it each half falls back to the caller's allocator alone
    const block: ?[]align(64) u8 = al.alignedAlloc(u8, .@"64", bytes[0] + bytes[1]) catch null;
    defer if (block) |b| al.free(b);
    const space: []u8 = block orelse &.{};
    const cut = @min(bytes[0], space.len);
    var locked: Locked = .init(al);
    const shared = locked.allocator();
    var job: Job(F) = .{
        .halves = halves,
        .stacks = .{ .init(space[0..cut], shared), .init(space[cut..], shared) },
        .threshold = threshold,
        .wants = .{ want - want / 2, want / 2 },
    };
    try threading.team(io, &job, 2);
    for (job.errs) |e| if (e) |x| return x;
}

fn Job(comptime F: type) type {
    return struct {
        const Self = @This();

        halves: [2]Half(F),
        stacks: [2]std.heap.BufferFirstAllocator,
        threshold: usize,
        wants: [2]u32,
        /// Each half's failure but `Canceled`, which ends the team.
        errs: [2]?bsvd.Error = .{ null, null },
        started: u32 = 1,

        /// `team`'s plan: both halves when a worker started, else the caller
        /// runs them in turn.
        pub fn plan(s: *Self, started: u32) u32 {
            s.started = started;
            return started;
        }

        pub fn work(s: *Self, io: Io, i: u32, lent: ?*threading.Lent) Io.Cancelable!void {
            _ = lent;
            try s.half(io, i);
            if (s.started == 1) try s.half(io, 1);
        }

        fn half(s: *Self, io: Io, i: usize) Io.Cancelable!void {
            const h = s.halves[i];
            bsvd.recurse(s.stacks[i].allocator(), io, F, h.diag, h.subdiag, h.u, h.v, s.threshold, s.wants[i]) catch |e| switch (e) {
                error.Canceled => return error.Canceled,
                else => s.errs[i] = e,
            };
        }
    };
}
