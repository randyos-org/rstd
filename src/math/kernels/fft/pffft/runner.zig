//! How a transform's steps run (N164, #918; real N174, #1056): `Serial` on the
//! caller, or `Threaded` in fixed chunks through `io` (the BLAS's
//! `threading.forEach`), each step ending before the next starts. Every
//! element sees the same operations either way, so the bits are the
//! serial plan's at any worker count.

const std = @import("std");
const threading = @import("../../blas/threading/__root__.zig");

const Io = std.Io;

/// `f(ctx, 0, count)` on the caller.
pub const Serial = struct {
    pub const Error = error{};
    parts: usize = 1,

    pub inline fn run(_: Serial, count: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize, usize) void) Error!void {
        f(ctx, 0, count);
    }
};

/// `f(ctx, lo, hi)` over `parts` even chunks of `0..count`, on up to
/// `workers` workers of `io`.
pub const Threaded = struct {
    pub const Error = Io.Cancelable;

    io: Io,
    parts: usize,
    workers: u32,

    pub fn run(t: Threaded, count: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize, usize) void) Error!void {
        const p: threading.Plan = .{ .chunks = .init(count, t.parts, .even, 1), .workers = t.workers };
        const W = struct {
            c: @TypeOf(ctx),
            fn each(w: @This(), ch: threading.Chunk) void {
                f(w.c, ch.start, ch.end);
            }
        };
        try threading.forEach(t.io, &p, W{ .c = ctx }, W.each);
    }
};

/// The part of a real pass (`rfftf.zig`, `rfftb.zig`) a call runs: rows
/// `k0..k1` of its `l1`, and of each the middle pairs `j0..j1` (vectors `2 +
/// 2 j` and the next, mirrored at `ido - 2 - 2 j`); the first column goes with
/// `j0 == 0`, an even `ido`'s last with `j1` at the end.
pub const RealRange = struct {
    k0: usize,
    k1: usize,
    j0: usize,
    j1: usize,

    /// The middle pairs of a pass of `ido` vectors a row.
    pub fn pairs(ido: usize) usize {
        return (ido - 1) / 2;
    }

    /// Whether the range ends a row: an even `ido`'s last column is its.
    pub fn last(r: RealRange, ido: usize) bool {
        return r.j1 >= pairs(ido);
    }
};
