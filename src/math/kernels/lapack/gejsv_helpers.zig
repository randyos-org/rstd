//! `gejsv`'s small matrix steps (#1026, #1029), as `dgejsv.f` and
//! `zgejsv.f` (Reference-LAPACK 3.12.0, `lapack-netlib/SRC/`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD) write them inline with `?COPY`,
//! `?LACGV`, `?LASET` and loops. Indices are the reference's, 1-based,
//! through `gejsv.zig`'s `View`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const driver = @import("gejsv.zig");

const Float = types.Float;
const isComplex = types.isComplex;

pub fn Steps(comptime T: type) type {
    const F = Float(T);
    const complex = isComplex(T);
    return struct {
        const View = driver.View(T);

        /// `?COPY(len, X(i, j), LDX, Y(j, i), 1)`: row `i` of `X` from column
        /// `j` into column `i` of `Y` from row `j`.
        pub fn rowToCol(x: View, y: View, i: usize, j: usize, len: usize) void {
            for (0..len) |k| y.at(j + k, i).* = x.at(i, j + k).*;
        }

        /// `ZLACGV(len, X(i, j), 1)`: `len` entries of column `j` from row
        /// `i` conjugated; nothing for a real `T`.
        pub fn conjCol(x: View, i: usize, j: usize, len: usize) void {
            if (complex) for (0..len) |k| {
                x.at(i + k, j).* = ops.conj(T, x.at(i + k, j).*);
            };
        }

        /// `?LASET(uplo, k, k, 0, 0, X(i, j))`.
        pub fn zeroTri(x: View, upper: bool, k: usize, i: usize, j: usize) void {
            for (0..k) |c| for (0..k) |r| {
                if ((upper and r <= c) or (!upper and r >= c)) x.at(i + r, j + c).* = ops.zero(T);
            };
        }

        /// `?LASET('A', rows, cols, 0, diag, X(i, j))`.
        pub fn fill(x: View, rows: usize, cols: usize, i: usize, j: usize, diag: T) void {
            for (0..cols) |c| for (0..rows) |r| {
                x.at(i + r, j + c).* = if (r == c) diag else ops.zero(T);
            };
        }

        /// `X(:, q)`'s rows permuted by `piv` (0-based): `X(piv(p), q) :=
        /// X(p, q)`, `?LAPMR`'s backward form.
        pub fn permuteRows(x: View, rows: usize, cols: usize, piv: []const usize, tmp: []T) void {
            for (1..cols + 1) |q| {
                for (1..rows + 1) |p| tmp[piv[p - 1]] = x.at(p, q).*;
                for (1..rows + 1) |p| x.at(p, q).* = tmp[p - 1];
            }
        }

        /// `JOBP`'s perturbation of columns `1 ..= nr`: entries below the
        /// diagonal no larger than `t = xsc |x(q, q)|`, and those above it,
        /// set to `sign(t, x)` (complex: `t`), the ones above negated with
        /// `neg`.
        pub fn perturbCols(x: View, rows: usize, nr: usize, xsc: F, neg: bool) void {
            for (1..nr + 1) |q| {
                const t = xsc * ops.abs(T, x.at(q, q).*);
                for (1..rows + 1) |p| {
                    const e = x.at(p, q);
                    if ((p > q and ops.abs(T, e.*) <= t) or p < q) e.* = signed(t, e.*);
                    if (neg and p < q) e.* = ops.neg(T, e.*);
                }
            }
        }

        /// Above the diagonal, entries no larger than `t = xsc min(|x(p, p)|,
        /// |x(q, q)|)` set to `sign(t, x)` (complex: `t`).
        pub fn perturbUpper(x: View, nr: usize, xsc: F) void {
            for (2..nr + 1) |p| for (1..p) |q| {
                const t = xsc * @min(ops.abs(T, x.at(p, p).*), ops.abs(T, x.at(q, q).*));
                if (ops.abs(T, x.at(q, p).*) <= t) x.at(q, p).* = signed(t, x.at(q, p).*);
            };
        }

        /// Below the diagonal, `x(p, q) := -sign(t, x(q, p))` (complex:
        /// `-t`), `t = xsc min(|x(p, p)|, |x(q, q)|)`.
        pub fn perturbLower(x: View, nr: usize, xsc: F) void {
            for (2..nr + 1) |p| for (1..p) |q| {
                const t = xsc * @min(ops.abs(T, x.at(p, p).*), ops.abs(T, x.at(q, q).*));
                x.at(p, q).* = ops.neg(T, signed(t, x.at(q, p).*));
            };
        }

        /// `DSIGN(t, x)`; `zgejsv.f` takes `DCMPLX(t, 0)` instead.
        pub fn signed(t: F, x: T) T {
            return if (complex) ops.scalar(T, t) else std.math.copysign(t, x);
        }

        /// `?LACPY('A', rows, cols, X, Y)`.
        pub fn copyAll(x: View, y: View, rows: usize, cols: usize) void {
            for (1..cols + 1) |j| for (1..rows + 1) |i| {
                y.at(i, j).* = x.at(i, j).*;
            };
        }
    };
}
