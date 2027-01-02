//! Tests: `geevx` against `geev`'s bits with job `.both`; on normal
//! matrices its `rconde` 1 and `rcondv` each eigenvalue's distance to the
//! rest; every balancing job's vectors by `A v = λ v`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const evd = @import("../evd.zig");
const schur = @import("../schur.zig");
const gx = @import("../geevx.zig");
const balance = @import("../balance.zig");

const testing = std.testing;
const Float = types.Float;
const isComplex = types.isComplex;
const Eigenvalues = schur.Eigenvalues;

fn fail(comptime T: type, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("geevx {s} n {d}: {s} {any}\n", .{ @typeName(T), n, what, value });
    return error.TestUnexpectedResult;
}

fn eig(comptime T: type, e: []T, n: usize) Eigenvalues(T) {
    return if (comptime isComplex(T)) e[0..n] else .{ .re = e[0..n], .im = e[n .. 2 * n] };
}

/// Eigenvalue `i` as a complex pair `(re, im)`.
fn at(comptime T: type, w: Eigenvalues(T), i: usize) [2]Float(T) {
    return if (comptime isComplex(T)) .{ w[i].re, w[i].im } else .{ w.re[i], w.im[i] };
}

test "geevx: geev's bits with job both, and its condition numbers in range" {
    const al = testing.allocator;
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_]usize{ 1, 2, 5, 12 }) |n| {
        const F = Float(T);
        const nn = n * n;
        const buf = try al.alloc(T, 6 * nn + 4 * n);
        defer al.free(buf);
        const a0 = buf[0..nn];
        const a = buf[nn .. 2 * nn];
        const vl = buf[2 * nn .. 3 * nn];
        const vr = buf[3 * nn .. 4 * nn];
        const vl2 = buf[4 * nn .. 5 * nn];
        const vr2 = buf[5 * nn .. 6 * nn];
        const w = eig(T, buf[6 * nn ..][0 .. 2 * n], n);
        const w2 = eig(T, buf[6 * nn + 2 * n ..][0 .. 2 * n], n);
        check.fill(T, a0, n * 3 + 2);
        @memcpy(a, a0);
        try evd.geev(al, check.io, T, .compute, .compute, n, a, n, w, vl, n, vr, n, null);
        @memcpy(a, a0);
        const fb = try al.alloc(F, 3 * n);
        defer al.free(fb);
        const r = try gx.geevx(al, check.io, T, .both, .compute, .compute, n, a, n, w2, vl2, n, vr2, n, fb[0..n], fb[n .. 2 * n], fb[2 * n ..], null);
        if (r.abnrm <= 0) return fail(T, n, "abnrm", r.abnrm);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(vl), std.mem.sliceAsBytes(vl2));
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(vr), std.mem.sliceAsBytes(vr2));
        for (0..n) |i| {
            if (at(T, w, i)[0] != at(T, w2, i)[0] or at(T, w, i)[1] != at(T, w2, i)[1]) return fail(T, n, "eigenvalue bits", i);
            const e = fb[n + i];
            const v = fb[2 * n + i];
            if (!(e > 0 and e <= 1 + 1e-4)) return fail(T, n, "rconde", .{ i, e });
            if (!(v > 0 and std.math.isFinite(v))) return fail(T, n, "rcondv", .{ i, v });
        }
    };
}

/// A normal `A = H D H` with `H` a Householder reflection and `D` the
/// diagonal `d`.
fn normal(comptime T: type, n: usize, d: []const Float(T), a: []T, v: []T) void {
    check.fill(T, v, n + 9);
    var vv: Float(T) = 0;
    for (v) |x| vv += ops.abs2(T, x);
    for (0..n) |j| for (0..n) |i| {
        // `H = I - 2 v vᴴ / vᴴv`, `A(i, j) = Σ_k H(i, k) d_k H(k, j)`
        var s = ops.zero(T);
        for (0..n) |k| {
            const hik = ops.sub(T, ops.scalar(T, if (i == k) 1 else 0), ops.mulReal(T, ops.mul(T, v[i], ops.conj(T, v[k])), 2 / vv));
            const hkj = ops.sub(T, ops.scalar(T, if (k == j) 1 else 0), ops.mulReal(T, ops.mul(T, v[k], ops.conj(T, v[j])), 2 / vv));
            s = ops.add(T, s, ops.mulReal(T, ops.mul(T, hik, hkj), d[k]));
        }
        a[i + j * n] = s;
    };
}

test "geevx: a normal matrix's rconde 1 and rcondv its eigenvalues' gaps" {
    const al = testing.allocator;
    inline for (.{ f64, types.Complex64 }) |T| for ([_]usize{ 2, 4, 9 }) |n| {
        const F = Float(T);
        const nn = n * n;
        const buf = try al.alloc(T, 3 * nn + 3 * n);
        defer al.free(buf);
        const a = buf[0..nn];
        const vl = buf[nn .. 2 * nn];
        const vr = buf[2 * nn .. 3 * nn];
        const v = buf[3 * nn ..][0..n];
        const w = eig(T, buf[3 * nn + n ..][0 .. 2 * n], n);
        const d = try al.alloc(F, 4 * n);
        defer al.free(d);
        // distinct, unevenly spaced
        for (0..n) |k| d[k] = @floatFromInt(k * k + 2 * k + 1);
        normal(T, n, d[0..n], a, v);
        const scale = d[n .. 2 * n];
        const rconde = d[2 * n .. 3 * n];
        const rcondv = d[3 * n ..];
        _ = try gx.geevx(al, check.io, T, .none, .compute, .compute, n, a, n, w, vl, n, vr, n, scale, rconde, rcondv, null);
        for (0..n) |i| {
            if (@abs(rconde[i] - 1) > 1e-10) return fail(T, n, "rconde", .{ i, rconde[i] });
            var gap = std.math.floatMax(F);
            for (0..n) |j| if (j != i) {
                const p = at(T, w, i);
                const q = at(T, w, j);
                gap = @min(gap, std.math.hypot(p[0] - q[0], p[1] - q[1]));
            };
            if (@abs(rcondv[i] - gap) > 1e-8 * gap) return fail(T, n, "rcondv", .{ i, rcondv[i], gap });
        }
        // `rcondv` alone takes no vectors
        normal(T, n, d[0..n], a, v);
        var none: [1]T = undefined;
        _ = try gx.geevx(al, check.io, T, .none, .none, .none, n, a, n, w, &none, 1, &none, 1, scale, null, rconde, null);
        for (0..n) |i| if (@abs(rconde[i] - rcondv[i]) > 1e-10 * rcondv[i]) return fail(T, n, "rcondv alone", .{ i, rconde[i], rcondv[i] });
    };
}

test "geevx: every balancing job's right vectors, A v = λ v; rconde needs both vectors" {
    const al = testing.allocator;
    const T = types.Complex64;
    const n = 7;
    var a0: [n * n]T = undefined;
    check.fill(T, &a0, 41);
    // a badly scaled column and row, for the scaling jobs
    for (0..n) |i| {
        a0[i + 2 * n] = ops.mulReal(T, a0[i + 2 * n], 1e6);
        a0[3 + i * n] = ops.mulReal(T, a0[3 + i * n], 1e-6);
    }
    var a: [n * n]T = undefined;
    var vr: [n * n]T = undefined;
    var w: [n]T = undefined;
    var scale: [n]f64 = undefined;
    var none: [1]T = undefined;
    for ([_]balance.Balancing{ .none, .permute, .scale, .both }) |job| {
        a = a0;
        _ = try gx.geevx(al, check.io, T, job, .none, .compute, n, &a, n, &w, &none, 1, &vr, n, &scale, null, null, null);
        for (0..n) |j| for (0..n) |i| {
            var s = ops.zero(T);
            for (0..n) |k| s = ops.add(T, s, ops.mul(T, a0[i + k * n], vr[k + j * n]));
            const r = ops.sub(T, s, ops.mul(T, w[j], vr[i + j * n]));
            if (ops.abs(T, r) > 1e-6) return fail(T, n, "A v - λ v", .{ job, j, i });
        };
    }
    var rc: [n]f64 = undefined;
    try testing.expectError(error.MissingVectors, gx.geevx(al, check.io, T, .both, .none, .compute, n, &a, n, &w, &none, 1, &vr, n, &scale, &rc, null, null));
}
