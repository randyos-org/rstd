//! A batch's transforms through `io`: as many at once as the scratch holds,
//! each run on a scratch slot of its own, the slots claimed by the BLAS's
//! `threading.forEach` (its workers, `Io.Dispatch` workaround and
//! floating-point state). Transforms are independent, so the bits depend on
//! neither the worker count nor the order; `runLanes` runs them a SIMD lane
//! each.

const std = @import("std");
const threading = @import("../blas/threading/__root__.zig");

const Io = std.Io;

/// `one(ctx, k, slot)` for every transform `k < count`, at most `slots` at
/// once; `slot` (below `slots`) is `k`'s scratch.
pub fn run(io: Io, count: usize, slots: usize, ctx: anytype, comptime one: fn (@TypeOf(ctx), usize, usize) void) Io.Cancelable!void {
    if (count == 0) return;
    const want = @min(count, slots);
    if (want <= 1) {
        for (0..count) |k| {
            try threading.checkCancel(io);
            one(ctx, k, 0);
        }
        return;
    }
    // a chunk per slot: chunk `index` owns slot `index`
    const p: threading.Plan = .{ .chunks = .init(count, want, .even, 1), .workers = @min(@as(u32, @intCast(@min(want, threading.chunks_max))), threading.cpuCount()) };
    const W = struct {
        c: @TypeOf(ctx),
        fn each(w: @This(), ch: threading.Chunk) void {
            for (ch.start..ch.end) |k| one(w.c, k, ch.index);
        }
    };
    try threading.forEach(io, &p, W{ .c = ctx }, W.each);
}

/// `run`, `lanes` transforms at a time while that many are left, as
/// PocketFFT's `general_nd`: `group(ctx, k0, slot)` runs `k0 .. k0 + lanes`
/// on slots `slot * lanes ..`, then `one` the rest. A lane keeps its
/// transform's bits, so the split changes none.
pub fn runLanes(io: Io, count: usize, slots: usize, lanes: usize, ctx: anytype, comptime group: fn (@TypeOf(ctx), usize, usize) void, comptime one: fn (@TypeOf(ctx), usize, usize) void) Io.Cancelable!void {
    const groups = if (lanes > 1 and slots >= lanes) count / lanes else 0;
    const G = struct {
        c: @TypeOf(ctx),
        lanes: usize,
        base: usize,
        fn each(g: @This(), j: usize, slot: usize) void {
            group(g.c, j * g.lanes, slot);
        }
        fn rest(g: @This(), k: usize, slot: usize) void {
            one(g.c, g.base + k, slot);
        }
    };
    const g: G = .{ .c = ctx, .lanes = lanes, .base = groups * lanes };
    if (groups > 0) try run(io, groups, slots / lanes, g, G.each);
    try run(io, count - g.base, slots, g, G.rest);
}
