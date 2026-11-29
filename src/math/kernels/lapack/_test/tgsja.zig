//! Tests: `tgsja` on upper triangular pairs (`k = 0`, `l = n`): `alpha /
//! beta` the singular values of `A B⁻¹` (`gesvd`'s), `Uᵀ A Q = diag(alpha)
//! R` and `Vᵀ B Q = diag(beta) R` with `R` the upper triangular result,
//! `U`, `V`, `Q` orthogonal; `lags2`'s triples make both products
//! triangular.

const std = @import("std");
const check = @import("../../blas/_test/check.zig");
const svd = @import("../svd.zig");
const ja = @import("../tgsja.zig");
const rotations = @import("../lags2.zig");

const testing = std.testing;

fn fail(comptime F: type, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("tgsja {s} n {d}: {s} {any}\n", .{ @typeName(F), n, what, value });
    return error.TestUnexpectedResult;
}

fn upperRandom(comptime F: type, n: usize, seed: u64, x: []F) void {
    check.fill(F, x, seed);
    for (0..n) |j| {
        for (j + 1..n) |i| x[i + j * n] = 0;
        x[j + j * n] = 2 + @abs(x[j + j * n]);
    }
}

/// `max |Xᵀ M Y - D R|`, `D` diagonal.
fn formError(comptime F: type, n: usize, x: []const F, m: []const F, y: []const F, d: []const F, r: []const F) F {
    var worst: F = 0;
    for (0..n) |i| for (0..n) |j| {
        var s: F = 0;
        for (0..n) |p| for (0..n) |q| {
            s += x[p + i * n] * m[p + q * n] * y[q + j * n];
        };
        worst = @max(worst, @abs(s - d[i] * r[i + j * n]));
    };
    return worst;
}

fn orthogonal(comptime F: type, n: usize, x: []const F) F {
    var worst: F = 0;
    for (0..n) |i| for (0..n) |j| {
        var s: F = 0;
        for (0..n) |p| s += x[p + i * n] * x[p + j * n];
        worst = @max(worst, @abs(s - @as(F, if (i == j) 1 else 0)));
    };
    return worst;
}

fn case(comptime F: type, n: usize) !void {
    const al = testing.allocator;
    const nn = n * n;
    const buf = try al.alloc(F, 9 * nn + 4 * n);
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
    const alpha = buf[9 * nn ..][0..n];
    const beta = buf[9 * nn + n ..][0..n];
    const work = buf[9 * nn + 2 * n ..][0 .. 2 * n];
    upperRandom(F, n, n * 5 + 1, a0);
    upperRandom(F, n, n * 5 + 2, b0);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const eps = std.math.floatEps(F);
    const tol = 20 * @as(F, @floatFromInt(n)) * eps * 8;
    _ = try ja.tgsja(F, check.io, .from_identity, .from_identity, .from_identity, n, n, n, 0, n, a, n, b, n, tol, tol, alpha, beta, u, n, v, n, q, n, work);
    const ftol = 200 * @as(F, @floatFromInt(n)) * eps * 10;
    for (alpha, beta) |c, s| if (@abs(c * c + s * s - 1) > ftol) return fail(F, n, "alpha² + beta²", .{ c, s });
    for ([_][]const F{ u, v, q }) |o| if (orthogonal(F, n, o) > ftol) return fail(F, n, "orthogonal", orthogonal(F, n, o));
    // `R` is the result's `A`, upper triangular
    for (0..n) |j| for (j + 1..n) |i| if (a[i + j * n] != 0) return fail(F, n, "R triangular", .{ i, j });
    const ea = formError(F, n, u, a0, q, alpha, a);
    const eb = formError(F, n, v, b0, q, beta, a);
    if (ea > ftol * 10 or eb > ftol * 10) return fail(F, n, "forms", .{ ea, eb });
    // `alpha / beta` against the singular values of `A B⁻¹`
    @memset(binv, 0);
    for (0..n) |c| {
        binv[c + c * n] = 1;
        var i = n;
        while (i > 0) {
            i -= 1;
            var s = binv[i + c * n];
            for (i + 1..n) |k| s -= b0[i + k * n] * binv[k + c * n];
            binv[i + c * n] = s / b0[i + i * n];
        }
    }
    for (0..n) |j| for (0..n) |i| {
        var s: F = 0;
        for (0..n) |k| s += a0[i + k * n] * binv[k + j * n];
        x[i + j * n] = s;
    };
    const sv = try al.alloc(F, 2 * n);
    defer al.free(sv);
    var none: [1]F = undefined;
    try svd.gesvd(al, check.io, F, .none, .none, n, n, x, n, sv[0..n], &none, 1, &none, 1, null);
    for (0..n) |i| sv[n + i] = alpha[i] / beta[i];
    std.mem.sort(F, sv[n..], {}, std.sort.desc(F));
    for (sv[0..n], sv[n..]) |want, got| if (@abs(want - got) > ftol * 10 * @max(want, 1)) return fail(F, n, "alpha / beta", .{ want, got });
}

test "tgsja: alpha / beta the singular values of A B⁻¹, Uᵀ A Q = diag(alpha) R, Vᵀ B Q = diag(beta) R" {
    inline for (.{ f32, f64 }) |F| for ([_]usize{ 1, 2, 3, 6, 10 }) |n| try case(F, n);
}

test "lags2: both products triangular, upper and lower" {
    const F = f64;
    for ([_]bool{ true, false }) |upper| {
        const a1: F = 1.5;
        const a2: F = -0.7;
        const a3: F = 2.25;
        const b1: F = 0.9;
        const b2: F = 1.1;
        const b3: F = -1.3;
        const r = rotations.lags2(F, upper, a1, a2, a3, b1, b2, b3);
        // `Uᵀ A Q` and `Vᵀ B Q` with `U = [csu snu; -snu csu]`
        const A = if (upper) [4]F{ a1, 0, a2, a3 } else [4]F{ a1, a2, 0, a3 };
        const B = if (upper) [4]F{ b1, 0, b2, b3 } else [4]F{ b1, b2, 0, b3 };
        const Uq = [4]F{ r.csu, -r.snu, r.snu, r.csu };
        const Vq = [4]F{ r.csv, -r.snv, r.snv, r.csv };
        const Qq = [4]F{ r.csq, -r.snq, r.snq, r.csq };
        for ([_][4]F{ A, B }, [_][4]F{ Uq, Vq }) |m, x| {
            var p: [4]F = undefined;
            for (0..2) |i| for (0..2) |j| {
                var s: F = 0;
                for (0..2) |k| for (0..2) |l| {
                    s += x[k + i * 2] * m[k + l * 2] * Qq[l + j * 2];
                };
                p[i + j * 2] = s;
            };
            // the zeroed entry: (1, 2) for upper's products, (2, 1) for lower's
            const z = if (upper) p[2] else p[1];
            try testing.expect(@abs(z) < 1e-12);
        }
    }
}
