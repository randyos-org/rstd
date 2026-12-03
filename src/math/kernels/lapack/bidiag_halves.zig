//! `divide_and_conquer`'s two halves at once, as faer v0.24.4's
//! `bidiag_svd.rs` runs them through `join_raw` (#780, `pair.zig`). Each
//! half takes its scratch from a block of its own, cut before either starts
//! (faer splits its `MemStack`), and past it the caller's allocator through
//! `Locked`. Each half computes what it computes serially, and level 3
//! gives the same bits for any worker count, so the result does not depend
//! on the split. A merge's two updates run at once too (`updates`).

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

/// A merge's `V := V Vm` and `U := U Um` at once, on `want` workers
/// (`pair.split`), as faer's `join_raw` runs `update_v` and `update_u` with
/// `U` whole (#1238): each allocates through `Locked`, and each product is
/// the one it computes alone, so the bits do not change.
pub fn updates(al: Allocator, io: Io, comptime F: type, vu: [2]Mat(F), ms: [2]Mat(F), k: usize, want: u32) ops.Error!void {
    var locked: Locked = .init(al);
    var ctx: Updates(F) = .{ .al = locked.allocator(), .vu = vu, .ms = ms, .k = k, .wants = pair.split(want) };
    return pair.both(io, ops.Error, &ctx, Updates(F).one);
}

fn Updates(comptime F: type) type {
    return struct {
        al: Allocator,
        vu: [2]Mat(F),
        ms: [2]Mat(F),
        k: usize,
        wants: [2]u32,

        fn one(c: *@This(), io: Io, i: usize) ops.Error!void {
            if (i == 0) return bsvd.updateV(c.al, io, F, c.vu[0], c.ms[0], c.k, c.wants[0]);
            return bsvd.updateU(c.al, io, F, c.vu[1], c.ms[1], c.k, c.wants[1]);
        }
    };
}
