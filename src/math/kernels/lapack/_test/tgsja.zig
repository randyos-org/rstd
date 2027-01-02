//! Tests: `tgsja` on upper triangular pairs (`k = 0`, `l = n`, real
//! diagonals): `alpha / beta` the singular values of `A B⁻¹` (`gesvd`'s),
//! `Uᴴ A Q = diag(alpha) R` and `Vᴴ B Q = diag(beta) R` with `R` the upper
//! triangular result, `U`, `V`, `Q` unitary; `lags2`'s triples make both
//! products triangular, real and complex.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const ja = @import("../tgsja.zig");
const rotations = @import("../lags2.zig");

const testing = std.testing;
const Float = types.Float;
const isComplex = types.isComplex;

fn fail(comptime T: type, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("tgsja {s} n {d}: {s} {any}\n", .{ @typeName(T), n, what, value });
    return error.TestUnexpectedResult;
}

fn upperRandom(comptime T: type, n: usize, seed: u64, x: []T) void {
    check.fill(T, x, seed);
    for (0..n) |j| {
        for (j + 1..n) |i| x[i + j * n] = ops.zero(T);
        x[j + j * n] = ops.scalar(T, 2 + ops.abs(T, x[j + j * n]));
    }
}

/// `max |Xᴴ M Y - D R|`, `D` real diagonal.
fn formError(comptime T: type, n: usize, x: []const T, m: []const T, y: []const T, d: []const Float(T), r: []const T) Float(T) {
    var worst: Float(T) = 0;
    for (0..n) |i| for (0..n) |j| {
        var s = ops.zero(T);
        for (0..n) |p| for (0..n) |q| {
            s = ops.add(T, s, ops.mul(T, ops.mulConj(T, x[p + i * n], m[p + q * n]), y[q + j * n]));
        };
        worst = @max(worst, ops.abs(T, ops.sub(T, s, ops.mulReal(T, r[i + j * n], d[i]))));
    };
    return worst;
}

fn unitary(comptime T: type, n: usize, x: []const T) Float(T) {
    var worst: Float(T) = 0;
    for (0..n) |i| for (0..n) |j| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mulConj(T, x[p + i * n], x[p + j * n]));
        worst = @max(worst, ops.abs(T, ops.sub(T, s, ops.scalar(T, if (i == j) 1 else 0))));
    };
    return worst;
}

fn case(comptime T: type, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const nn = n * n;
    const buf = try al.alloc(T, 9 * nn + 2 * n);
    defer al.free(buf);
    const a0 = buf[0..nn];
    const b0 = buf[nn .. 2 * nn];
    const a = buf[2 * nn .. 3 * nn];
    const b = buf[3 * nn .. 4 * nn];
    const u = buf[4 * nn .. 5 * nn];
    const v = buf[5 * nn .. 6 * nn];
    const q = buf[6 * nn .. 7 * nn];
    const x = buf[7 * nn .. 8 * nn];
    const binv = buf[8 * nn .. 9 * nn];
    const work = buf[9 * nn ..][0 .. 2 * n];
    const ab = try al.alloc(F, 4 * n);
    defer al.free(ab);
    const alpha = ab[0..n];
    const beta = ab[n .. 2 * n];
    upperRandom(T, n, n * 5 + 1, a0);
    upperRandom(T, n, n * 5 + 2, b0);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const eps = std.math.floatEps(F);
    const tol = 20 * @as(F, @floatFromInt(n)) * eps * 8;
    _ = try ja.tgsja(T, check.io, .from_identity, .from_identity, .from_identity, n, n, n, 0, n, a, n, b, n, tol, tol, alpha, beta, u, n, v, n, q, n, work);
    const ftol = 200 * @as(F, @floatFromInt(n)) * eps * 10;
    for (alpha, beta) |c, s| if (@abs(c * c + s * s - 1) > ftol) return fail(T, n, "alpha² + beta²", .{ c, s });
    for ([_][]const T{ u, v, q }) |o| if (unitary(T, n, o) > ftol) return fail(T, n, "unitary", unitary(T, n, o));
    // `R` is the result's `A`, upper triangular with a real diagonal
    for (0..n) |j| {
        for (j + 1..n) |i| if (!ops.isZero(T, a[i + j * n])) return fail(T, n, "R triangular", .{ i, j });
        if (comptime isComplex(T)) if (a[j + j * n].im != 0) return fail(T, n, "R's diagonal real", j);
    }
    const ea = formError(T, n, u, a0, q, alpha, a);
    const eb = formError(T, n, v, b0, q, beta, a);
    if (ea > ftol * 10 or eb > ftol * 10) return fail(T, n, "forms", .{ ea, eb });
    // `alpha / beta` against the singular values of `A B⁻¹`
    @memset(binv, ops.zero(T));
    for (0..n) |c| {
        binv[c + c * n] = ops.one(T);
        var i = n;
        while (i > 0) {
            i -= 1;
            var s = binv[i + c * n];
            for (i + 1..n) |k| s = ops.sub(T, s, ops.mul(T, b0[i + k * n], binv[k + c * n]));
            binv[i + c * n] = ops.mulReal(T, s, 1 / ops.re(T, b0[i + i * n]));
        }
    }
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |k| s = ops.add(T, s, ops.mul(T, a0[i + k * n], binv[k + j * n]));
        x[i + j * n] = s;
    };
    const sv = ab[2 * n ..];
    var none: [1]T = undefined;
    try svd.gesvd(al, check.io, T, .none, .none, n, n, x, n, sv[0..n], &none, 1, &none, 1, null);
    for (0..n) |i| sv[n + i] = alpha[i] / beta[i];
    auxiliary.lasrt(F, .decreasing, sv[n..]);
    for (sv[0..n], sv[n..]) |want, got| if (@abs(want - got) > ftol * 10 * @max(want, 1)) return fail(T, n, "alpha / beta", .{ want, got });
}

test "tgsja: alpha / beta the singular values of A B⁻¹, Uᴴ A Q = diag(alpha) R, Vᴴ B Q = diag(beta) R" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_]usize{ 1, 2, 3, 6, 10 }) |n| try case(T, n);
}

/// `Uᴴ M Q`'s entry that `lags2` zeroes, `M` a 2 x 2 triangular pair member.
fn zeroed(comptime T: type, upper: bool, m: [4]T, cu: Float(T), su: T, cq: Float(T), sq: T) T {
    // `U = [c s; -conj(s) c]`, column-major
    const uq = [4]T{ ops.scalar(T, cu), ops.neg(T, ops.conj(T, su)), su, ops.scalar(T, cu) };
    const qq = [4]T{ ops.scalar(T, cq), ops.neg(T, ops.conj(T, sq)), sq, ops.scalar(T, cq) };
    const i: usize = if (upper) 0 else 1;
    const j: usize = if (upper) 1 else 0;
    var s = ops.zero(T);
    for (0..2) |k| for (0..2) |l| {
        s = ops.add(T, s, ops.mul(T, ops.mulConj(T, uq[k + i * 2], m[k + l * 2]), qq[l + j * 2]));
    };
    return s;
}

test "lags2: both products triangular, upper and lower, real and complex" {
    inline for (.{ f64, types.Complex64 }) |T| for ([_]bool{ true, false }) |upper| {
        const a1: f64 = 1.5;
        const a3: f64 = 2.25;
        const b1: f64 = 0.9;
        const b3: f64 = -1.3;
        const a2: T = if (comptime isComplex(T)) T.init(-0.7, 0.4) else -0.7;
        const b2: T = if (comptime isComplex(T)) T.init(1.1, -0.6) else 1.1;
        const r = if (comptime isComplex(T)) rotations.lags2Complex(T, upper, a1, a2, a3, b1, b2, b3) else rotations.lags2(T, upper, a1, a2, a3, b1, b2, b3);
        const z = ops.zero(T);
        const sa = ops.scalar;
        const A = if (upper) [4]T{ sa(T, a1), z, a2, sa(T, a3) } else [4]T{ sa(T, a1), a2, z, sa(T, a3) };
        const B = if (upper) [4]T{ sa(T, b1), z, b2, sa(T, b3) } else [4]T{ sa(T, b1), b2, z, sa(T, b3) };
        try testing.expect(ops.abs(T, zeroed(T, upper, A, r.csu, r.snu, r.csq, r.snq)) < 1e-12);
        try testing.expect(ops.abs(T, zeroed(T, upper, B, r.csv, r.snv, r.csq, r.snq)) < 1e-12);
    };
}
