//! `?GEHD2`, the unblocked Hessenberg reduction, with `?LARF1F`, `ILA?LC`
//! and `ILA?LR`: Reference-LAPACK (`lapack-netlib/SRC/dgehd2.f`,
//! `zgehd2.f`, `dlarf1f.f`, `zlarf1f.f`, `iladlc.f`, `iladlr.f`, OpenBLAS
//! v0.3.34; modified BSD). `gehrd` takes it up to `maxOrder` rows (issue
//! #1355). Indices are 0-based.

const std = @import("std");
const sysinfo = @import("builtin");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const blas_calls = @import("blas_calls.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;

const apple = sysinfo.target.cpu.arch.isAarch64() and sysinfo.target.os.tag.isDarwin();

/// `ILAENV(3, 'DGEHRD')` (`ilaenv.f`: 128): `?GEHRD` reduces up to this
/// many rows and columns (`nh`) by `?GEHD2` alone.
pub const nx = 128;

/// The largest `nh` that `gehrd` reduces by `?GEHD2`: `nx` for complex; for
/// real types less, as faer's blocked reduction (`hessenberg.zig`) overtook
/// it on Zen 3, one thread (issue #1355): `f64` took 0.99 of `gehd2`'s time
/// at order 80, 0.90 at 96, 0.75 at 128; `f32` 1.09 at 96, 0.97 at 112, 0.90
/// at 128. Complex stayed 1.06 to 1.39 at 128. `f64` and complex `f64` from
/// 32 since issue #1452: at n = 64 to 128, 0.74 to 0.99 of the time on Zen 5
/// and the M6; `f32` and complex `f32` too on Apple cores (the M6: s 128 0.61
/// to 0.85 of OpenBLAS, c 128 1.00 to 1.37), as they lost at 64 on Zen 5.
pub fn maxOrder(comptime T: type) usize {
    if (apple) return 32;
    return switch (T) {
        f64, std.math.Complex(f64) => 32,
        f32 => 96,
        else => nx,
    };
}

/// `?GEHD2`: `A := Qᴴ A Q`, upper Hessenberg in rows and columns `lo..hi`
/// of the `n x n` `a` (`hi` past the end), one reflection at a time, each
/// applied from the right to rows `0..hi` and from the left to columns
/// past it; `v` below the subdiagonal, `tau` (`n - 1`) at `lo..hi - 1`.
/// `work` holds `n`.
pub fn gehd2(al: Allocator, io: Io, comptime T: type, a: Mat(T), lo: usize, hi: usize, tau: []T, work: []T) Error!void {
    const n = a.rows;
    for (lo..hi -| 1) |i| {
        const k = hi - i - 2;
        const x = a.col(i) + @min(i + 2, n - 1);
        tau[i] = try auxiliary.larfg(io, T, a.at(i + 1, i), .{ .data = x[0..k], .n = k, .stride = 1 });
        const v = a.col(i) + i + 1;
        try larf1f(al, io, T, false, v, 1, tau[i], a.sub(0, i + 1, hi, hi - i - 1), work);
        try larf1f(al, io, T, true, v, 1, ops.conj(T, tau[i]), a.sub(i + 1, i + 1, hi - i - 1, n - i - 1), work);
    }
}

/// `?LARF1F`: `C := H C` (`left`, `v` of `c.rows`) or `C H` (`v` of
/// `c.cols`), `H = I - tau v vᴴ`, `v(0) = 1` not read, `v` `incv` apart;
/// trailing zeros of `v` and of `C` skipped. `work` holds `C`'s other
/// extent.
pub fn larf1f(al: Allocator, io: Io, comptime T: type, left: bool, v: [*]T, incv: usize, tau: T, c: Mat(T), work: []T) Error!void {
    if (ops.isZero(T, tau)) return;
    var lastv = if (left) c.rows else c.cols;
    while (lastv > 1 and ops.isZero(T, v[(lastv - 1) * incv])) lastv -= 1;
    const lastc = if (left) ilalc(T, c.sub(0, 0, lastv, c.cols)) else ilalr(T, c.sub(0, 0, c.rows, lastv));
    if (lastc == 0) return;
    const one = ops.one(T);
    const ntau = ops.neg(T, tau);
    const w = work.ptr;
    if (lastv == 1) {
        // `v = 1`: `C := (1 - tau) C`
        const s = ops.sub(T, one, tau);
        return if (left) blas_calls.scalComplex(io, T, lastc, s, c.ptr, c.ld) else blas_calls.scalComplex(io, T, lastc, s, c.ptr, 1);
    }
    const v2 = v + incv;
    if (left) {
        // w := C(1.., :)ᴴ v(1..) + conj(C(0, :)); C(0, :) -= tau conj(w);
        // C(1.., :) -= tau v(1..) wᴴ
        try blas_calls.gemv(al, io, T, .c, one, c.sub(1, 0, lastv - 1, lastc), v2, incv, ops.zero(T), w, 1);
        for (0..lastc) |j| w[j] = ops.add(T, w[j], ops.conj(T, c.get(0, j)));
        for (0..lastc) |j| c.at(0, j).* = ops.sub(T, c.get(0, j), ops.mul(T, tau, ops.conj(T, w[j])));
        try blas_calls.gerc(al, io, T, ntau, v2, incv, w, 1, c.sub(1, 0, lastv - 1, lastc));
    } else {
        // w := C(:, 1..) v(1..) + C(:, 0); C(:, 0) -= tau w;
        // C(:, 1..) -= tau w v(1..)ᴴ
        try blas_calls.gemv(al, io, T, .n, one, c.sub(0, 1, lastc, lastv - 1), v2, incv, ops.zero(T), w, 1);
        try blas_calls.axpy(io, T, lastc, one, c.ptr, 1, w, 1);
        try blas_calls.axpy(io, T, lastc, ntau, w, 1, c.ptr, 1);
        try blas_calls.gerc(al, io, T, ntau, w, 1, v2, incv, c.sub(0, 1, lastc, lastv - 1));
    }
}

/// `ILA?LC`: the number of `c`'s columns up to its last nonzero one.
fn ilalc(comptime T: type, c: Mat(T)) usize {
    if (c.rows == 0 or c.cols == 0) return 0;
    if (!ops.isZero(T, c.get(0, c.cols - 1)) or !ops.isZero(T, c.get(c.rows - 1, c.cols - 1))) return c.cols;
    var j = c.cols;
    while (j > 0) : (j -= 1) {
        for (0..c.rows) |i| if (!ops.isZero(T, c.get(i, j - 1))) return j;
    }
    return 0;
}

/// `ILA?LR`: the number of `c`'s rows up to its last nonzero one.
fn ilalr(comptime T: type, c: Mat(T)) usize {
    if (c.rows == 0 or c.cols == 0) return 0;
    if (!ops.isZero(T, c.get(c.rows - 1, 0)) or !ops.isZero(T, c.get(c.rows - 1, c.cols - 1))) return c.rows;
    var last: usize = 0;
    for (0..c.cols) |j| {
        var i = c.rows;
        while (i > 0 and ops.isZero(T, c.get(i - 1, j))) i -= 1;
        last = @max(last, i);
    }
    return last;
}
