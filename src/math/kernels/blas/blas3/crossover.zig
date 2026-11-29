//! The level-3 crossover: a core whose object has a small-order set
//! (`kernels.zig`'s `hasSmallOrder`) runs a call under the order here on
//! that set's table (`select.tableFor`), as upstream's small-matrix rules
//! (`GEMM_SMALL_MATRIX_PERMIT`) take small calls past the main kernels.
//! `vortexm4`'s real kernels run on the 64-row SME2 tile, which loses to the
//! NEON tile at small orders. Its orders are the M6's, one thread: for each
//! routine, the smallest order of 64 to 1024 (and the midpoints) from which
//! the SME2 tile led the NEON one in both races (issue #586).

const std = @import("std");
const sysinfo = @import("builtin");
const coretypes = @import("../cpu/coretypes.zig");

/// What a crossover is timed for: a level-3 routine, or a LAPACK driver whose
/// own blocking reads the table. `gemm` has none: the real one goes to the
/// SME2 direct kernels first (`gemm/sme2/driver.zig`).
pub const Routine = enum { symm, syrk, trmm, trsm, getrf, potrf, trtri, lauum };

/// Whether a core of this target can have a small-order set for `T`.
pub fn possible(comptime T: type) bool {
    return sysinfo.target.cpu.arch == .aarch64 and (T == f32 or T == f64);
}

/// The order under which `core` runs `routine` on `T` on its small-order
/// table; 0 for never.
pub fn order(core: anytype, comptime T: type, routine: Routine) u64 {
    if (comptime @TypeOf(core) != coretypes.Arm64CoreType or !possible(T)) return 0;
    if (core != .vortexm4) return 0;
    const s = T == f32;
    return switch (routine) {
        .symm => 0,
        .syrk => 96,
        .trmm => 192,
        .trsm => 256,
        .getrf => if (s) 384 else 256,
        .potrf => 512,
        .trtri => 768,
        .lauum => if (s) 256 else 384,
    };
}

/// Whether a call of `m n k` multiply-adds (rows, columns, depth) is under
/// `core`'s crossover for `routine`.
pub fn below(core: anytype, comptime T: type, routine: Routine, m: usize, n: usize, k: usize) bool {
    const c = order(core, T, routine);
    if (c == 0) return false;
    const mn = std.math.mul(u64, m, n) catch return false;
    const v = std.math.mul(u64, mn, k) catch return false;
    return v < c * c * c;
}
