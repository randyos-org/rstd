//! `divide_and_conquer`'s two halves at once, as faer v0.24.4's
//! `bidiag_svd.rs` runs them through `join_raw` (#780, `pair.zig`). Each
//! half takes its scratch from a block of its own, cut before either starts
//! (faer splits its `MemStack`), and past it the caller's allocator through
//! `Locked`. Each half computes what it computes serially, and level 3
//! gives the same bits for any worker count, so the result does not depend
//! on the split.

const std = @import("std");
const ops = @import("ops.zig");
const bsvd = @import("bidiag_svd.zig");
const pair = @import("pair.zig");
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

/// Both halves, on `want` workers (`pair.split`).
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
    var ctx: Ctx(F) = .{
        .halves = halves,
        .stacks = .{ .init(space[0..cut], shared), .init(space[cut..], shared) },
        .threshold = threshold,
        .wants = pair.split(want),
    };
    return pair.both(io, bsvd.Error, &ctx, Ctx(F).half);
}

fn Ctx(comptime F: type) type {
    return struct {
        halves: [2]Half(F),
        stacks: [2]std.heap.BufferFirstAllocator,
        threshold: usize,
        wants: [2]u32,

        fn half(c: *@This(), io: Io, i: usize) bsvd.Error!void {
            const h = c.halves[i];
            return bsvd.recurse(c.stacks[i].allocator(), io, F, h.diag, h.subdiag, h.u, h.v, c.threshold, c.wants[i]);
        }
    };
}
