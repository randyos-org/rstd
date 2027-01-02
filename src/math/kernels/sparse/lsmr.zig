//! LSMR, for least squares: `min ‖b - A x‖`, or with `damp`,
//! `min ‖[b; 0] - [A; damp I] x‖`; any shape and rank.
//!
//! Ported from SciPy (BSD-3, `LICENSE`): `scipy/sparse/linalg/_isolve/lsmr.py`
//! `lsmr` and `lsqr.py`'s `_sym_ortho`, commit 19b7878; itself Fong and
//! Saunders' LSMR (SIAM J. Sci. Comput. 33(5), 2011).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../lapack/ops.zig");
const it = @import("iterative.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const LinearOperator = it.LinearOperator;
const SolveError = it.SolveError;
const SolveReport = it.SolveReport;

/// LSMR over `a` (`m x n`, `y := A x`) and `at` (`y := Aᴴ x`), from SciPy's
/// `lsmr` with its default `conlim` of 1e8; `m` is `b.len`, `n` is `x.len`.
/// `x` holds the first guess and gets the solution. SciPy's stopping
/// tests: `‖r‖ <= btol ‖b‖ + atol ‖A‖ ‖x‖` (a solution), or
/// `‖Aᴴ r‖ <= atol ‖A‖ ‖r‖` (a least-squares solution), or `cond(A)` past
/// `conlim`, or those at roundoff; `‖r‖`, `‖A‖` and `cond(A)` are the
/// recurrence's estimates, with `damp` taken into `A` and `r`. The report's
/// residual is the estimate `‖r‖ / ‖b‖`; 0 for a zero `b`.
/// `error.NoConvergence`: no test met in `max_iterations`.
pub fn lsmr(allocator: Allocator, io: Io, comptime T: type, a: LinearOperator(T), at: LinearOperator(T), damp: Float(T), atol: Float(T), btol: Float(T), max_iterations: usize, b: []const T, x: []T) SolveError!SolveReport {
    const F = Float(T);
    const m = b.len;
    const n = x.len;
    const work = try allocator.alloc(T, 2 * m + 4 * n);
    defer allocator.free(work);
    const u = work[0..m];
    const av = work[m .. 2 * m];
    const v = work[2 * m ..][0..n];
    const h = work[2 * m + n ..][0..n];
    const hbar = work[2 * m + 2 * n ..][0..n];
    const atu = work[2 * m + 3 * n ..][0..n];
    const one = ops.one(T);

    const normb = it.nrm2(io, T, b);
    if (it.anyNonzero(T, x)) try it.residual(io, T, a, b, x, u) else @memcpy(u, b);
    var beta = it.nrm2(io, T, u);
    var alpha: F = 0;
    if (beta > 0) {
        try it.scalReal(io, T, 1 / beta, u);
        try at.apply(at.ctx, io, u, v);
        alpha = it.nrm2(io, T, v);
    } else @memset(v, ops.zero(T));
    if (alpha > 0) try it.scalReal(io, T, 1 / alpha, v);

    var zetabar = alpha * beta;
    var alphabar = alpha;
    var rho: F = 1;
    var rhobar: F = 1;
    var cbar: F = 1;
    var sbar: F = 0;
    @memcpy(h, v);
    @memset(hbar, ops.zero(T));
    var betadd = beta;
    var betad: F = 0;
    var rhodold: F = 1;
    var tautildeold: F = 0;
    var thetatilde: F = 0;
    var zeta: F = 0;
    var d: F = 0;
    var norm_a2 = alpha * alpha;
    var maxrbar: F = 0;
    var minrbar = std.math.inf(F);
    // SciPy's default `conlim`
    const ctol: F = 1 / @as(F, 1e8);

    // `x` (or `x₀`) already solves it, or `b` is zero
    if (alpha * beta == 0) return .{ .iterations = 0, .residual = if (normb == 0) 0 else @floatCast(beta / normb) };
    if (normb == 0) {
        @memset(x, ops.zero(T));
        return .{ .iterations = 0, .residual = 0 };
    }
    if (max_iterations == 0) return error.NoConvergence;

    var itn: usize = 0;
    while (true) {
        itn += 1;
        // the bidiagonalization: `u := A v - alpha u`, `v := Aᴴ u - beta v`
        try a.apply(a.ctx, io, v, av);
        try it.scalReal(io, T, -alpha, u);
        try it.axpy(io, T, one, av, u);
        beta = it.nrm2(io, T, u);
        if (beta > 0) {
            try it.scalReal(io, T, 1 / beta, u);
            try at.apply(at.ctx, io, u, atu);
            try it.scalReal(io, T, -beta, v);
            try it.axpy(io, T, one, atu, v);
            alpha = it.nrm2(io, T, v);
            if (alpha > 0) try it.scalReal(io, T, 1 / alpha, v);
        }

        // the rotations: `damp` out, then the lower bidiagonal to upper
        const hat = symOrtho(F, alphabar, damp);
        const rhoold = rho;
        const q = symOrtho(F, hat.r, beta);
        rho = q.r;
        const thetanew = q.s * alpha;
        alphabar = q.c * alpha;
        const rhobarold = rhobar;
        const zetaold = zeta;
        const thetabar = sbar * rho;
        const rhotemp = cbar * rho;
        const qbar = symOrtho(F, cbar * rho, thetanew);
        cbar = qbar.c;
        sbar = qbar.s;
        rhobar = qbar.r;
        zeta = cbar * zetabar;
        zetabar = -sbar * zetabar;

        // `h`, `hbar` and `x`
        try it.scalReal(io, T, -(thetabar * rho / (rhoold * rhobarold)), hbar);
        try it.axpy(io, T, one, h, hbar);
        try it.axpy(io, T, ops.scalar(T, zeta / (rho * rhobar)), hbar, x);
        try it.scalReal(io, T, -(thetanew / rho), h);
        try it.axpy(io, T, one, v, h);

        // `‖r‖`: the rotations applied to `beta`'s
        const betaacute = hat.c * betadd;
        const betacheck = -hat.s * betadd;
        const betahat = q.c * betaacute;
        betadd = -q.s * betaacute;
        const thetatildeold = thetatilde;
        const tilde = symOrtho(F, rhodold, thetabar);
        thetatilde = tilde.s * rhobar;
        rhodold = tilde.c * rhobar;
        betad = -tilde.s * betad + tilde.c * betahat;
        tautildeold = (zetaold - thetatildeold * tautildeold) / tilde.r;
        const taud = (zeta - thetatilde * tautildeold) / rhodold;
        d += betacheck * betacheck;
        const normr = @sqrt(d + (betad - taud) * (betad - taud) + betadd * betadd);

        // `‖A‖`, `cond(A)`, `‖Aᴴ r‖`, `‖x‖`
        norm_a2 += beta * beta;
        const norm_a = @sqrt(norm_a2);
        norm_a2 += alpha * alpha;
        maxrbar = @max(maxrbar, rhobarold);
        if (itn > 1) minrbar = @min(minrbar, rhobarold);
        const cond_a = @max(maxrbar, rhotemp) / @min(minrbar, rhotemp);
        const normar = @abs(zetabar);
        const normx = it.nrm2(io, T, x);

        // SciPy's `istop`: 1 to 6 met, 7 the limit
        const test1 = normr / normb;
        const test2 = if (norm_a * normr != 0) normar / (norm_a * normr) else std.math.inf(F);
        const test3 = 1 / cond_a;
        const t1 = test1 / (1 + norm_a * normx / normb);
        const rtol = btol + atol * norm_a * normx / normb;
        var istop: u8 = 0;
        if (itn >= max_iterations) istop = 7;
        if (1 + test3 <= 1) istop = 6;
        if (1 + test2 <= 1) istop = 5;
        if (1 + t1 <= 1) istop = 4;
        if (test3 <= ctol) istop = 3;
        if (test2 <= atol) istop = 2;
        if (test1 <= rtol) istop = 1;
        if (istop == 7) return error.NoConvergence;
        if (istop != 0) return it.report(itn, normr, normb);
    }
}

/// A Givens rotation `[c s; -s c]` taking `(a, b)` to `(r, 0)`: SciPy's
/// `_sym_ortho` (S.-C. Choi's `SymOrtho`).
fn symOrtho(comptime F: type, a: F, b: F) struct { c: F, s: F, r: F } {
    if (b == 0) return .{ .c = std.math.sign(a), .s = 0, .r = @abs(a) };
    if (a == 0) return .{ .c = 0, .s = std.math.sign(b), .r = @abs(b) };
    if (@abs(b) > @abs(a)) {
        const tau = a / b;
        const s = std.math.sign(b) / @sqrt(1 + tau * tau);
        return .{ .c = s * tau, .s = s, .r = b / s };
    }
    const tau = b / a;
    const c = std.math.sign(a) / @sqrt(1 + tau * tau);
    return .{ .c = c, .s = c * tau, .r = a / c };
}
