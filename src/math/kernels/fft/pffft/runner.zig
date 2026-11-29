//! How a complex transform's steps run (N164, #918): `Serial` on the
//! caller, or `Threaded` in fixed chunks through `io` (the BLAS's
//! `threading.forEach`), each step ending before the next starts. Every
//! element sees the same operations either way, so the bits are the
//! serial plan's at any worker count.

const std = @import("std");
const threading = @import("../../blas/threading.zig");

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
