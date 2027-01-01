//! `power10`'s small-matrix kernels (`kernel/power/[sd]gemm_small_kernel_{nn,nt,tn,tt}_power10.c`,
//! with `B0`; `v0.3.34-794-gdbf2c24c9`, BSD-3-Clause, the OpenBLAS Project)
//! on the generic kernels' `@Vector` blocks: the same sums, in order and
//! fused as MMA's `xvf32gerpp` and `xvf64gerpp` and `vec_madd` take them,
//! and upstream's two stores. Complex keeps the generic ones, as upstream.

const gk = @import("kernel/__root__.zig");
const small_kernel = @import("small_kernel.zig");

const At = small_kernel.At;

/// The small kernels of `T`: POWER10's for `f32` and `f64`, the generic
/// ones otherwise.
pub fn Kernels(comptime T: type, comptime geo: gk.Geometry) type {
    return if (T == f32 or T == f64) small_kernel.RealSmall(T, geo, Store) else small_kernel.Kernels(T, geo);
}

/// The MMA and vector blocks' `vec_madd(sum, alpha, vec_mul(C, beta))`, but
/// `(C*beta) + alpha*sum` as C contracts it where upstream's tail loops
/// store one row (`SAVE_4x1_VSR`, `SAVE_2x1_VSR`, the scalar loop).
pub const Store = struct {
    pub inline fn update(comptime A: type, comptime lanes: usize, comptime ta: bool, comptime tb: bool, at: At, c: gk.Lanes(A, lanes), s: gk.Lanes(A, lanes), alpha: A, beta: A) gk.Lanes(A, lanes) {
        _ = ta;
        // a vector holds an even count of rows from an even one, so never the odd last
        if (comptime lanes != 1 and lanes % 2 != 0) @compileError("odd vector length");
        const al = gk.splat(A, lanes, alpha);
        const be = gk.splat(A, lanes, beta);
        if (lanes == 1 and contracted(A, tb, at)) return gk.madd(A, 1, c, be, al * s);
        return gk.madd(A, lanes, s, al, c * be);
    }

    /// Whether upstream stores `at`'s element from a single-row tail: the
    /// odd last row in `sgemm` and in `dgemm`'s `nt` and `tt`; `nn` and
    /// `tn` keep MMA there (`SAVE_4x1_ACC`, `SAVE_2x1_ACC`) but in the
    /// scalar corner, the odd last row's odd last column.
    pub fn contracted(comptime A: type, comptime tb: bool, at: At) bool {
        const last_row = at.m % 2 == 1 and at.i == at.m - 1;
        if (A == f32 or tb) return last_row;
        return last_row and at.n % 2 == 1 and at.j == at.n - 1;
    }
};
