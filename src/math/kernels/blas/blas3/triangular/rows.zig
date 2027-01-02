//! The left drivers' copies of `A` by row ranges, so the parts of a threaded
//! call each pack panels of a shared block (`shared.zig`): rows `r` on of a
//! block land `r` panels' rows into it, as the whole copy places them.

const rstd = @import("rstd");
const Vtable = rstd.math.kernels.blas.Vtable;
const troot = @import("__root__.zig");

const TriCopy = troot.TriCopy;
const opAt = troot.opAt;
const triPack = troot.triPack;

/// `trmm`'s triangle copy of rows from `y`, `depth` deep from `x`.
pub fn TrmmRows(comptime T: type) type {
    return struct {
        vt: *const Vtable,
        tc: TriCopy,
        unit: bool,
        depth: usize,
        a: [*]T,
        lda: usize,
        x: usize,
        y: usize,

        pub fn pack(c: @This(), r: usize, k: usize, dst: [*]T) void {
            triPack(T, c.vt, .trmm, .i, c.tc, c.unit, c.depth, k, c.a, c.lda, c.x, c.y + r, 0, dst);
        }
    };
}

/// `trsm`'s triangle copy of `op(A)` at `a`, its rows `offset` below the
/// diagonal's start.
pub fn TrsmRows(comptime T: type) type {
    return struct {
        vt: *const Vtable,
        tc: TriCopy,
        unit: bool,
        trans: bool,
        depth: usize,
        a: [*]T,
        lda: usize,
        offset: usize,

        pub fn pack(c: @This(), r: usize, k: usize, dst: [*]T) void {
            triPack(T, c.vt, .trsm, .i, c.tc, c.unit, c.depth, k, opAt(T, c.trans, c.a, c.lda, r, 0), c.lda, 0, 0, @intCast(c.offset + r), dst);
        }
    };
}

/// `copy`'s rectangle of `op(A)` at `a`: the drivers' `rowsCopy`.
pub fn CopyRows(comptime T: type, comptime copy: anytype) type {
    return struct {
        vt: *const Vtable,
        trans: bool,
        depth: usize,
        a: [*]T,
        lda: usize,

        pub fn pack(c: @This(), r: usize, k: usize, dst: [*]T) void {
            copy(T, c.vt, c.trans, c.depth, k, opAt(T, c.trans, c.a, c.lda, r, 0), c.lda, dst);
        }
    };
}
