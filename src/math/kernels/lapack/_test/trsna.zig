//! Tests: `trsna` against `trsen`'s condition numbers of each eigenvalue
//! alone, on Schur forms from `gees` with `trevc3`'s eigenvectors; a
//! selection's `sep` the same as the full run's.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const schur = @import("../schur.zig");
const trevc = @import("../trevc.zig");
const trsen_mod = @import("../trsen.zig");
const sna = @import("../trsna.zig");

const testing = std.testing;
const Float = types.Float;
const isComplex = types.isComplex;
const Eigenvalues = schur.Eigenvalues;

fn fail(comptime T: type, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("trsna {s} n {d}: {s} {any}\n", .{ @typeName(T), n, what, value });
    return error.TestUnexpectedResult;
}

fn case(comptime T: type, n: usize) !void {
    const al = testing.allocator;
    const F = Float(T);
    const nn = n * n;
    const buf = try al.alloc(T, 4 * nn + 2 * n);
    defer al.free(buf);
    const t = buf[0..nn];
    const vl = buf[nn .. 2 * nn];
    const vr = buf[2 * nn .. 3 * nn];
    const tc = buf[3 * nn .. 4 * nn];
    const we = buf[4 * nn ..];
    const w: Eigenvalues(T) = if (comptime isComplex(T)) we[0..n] else .{ .re = we[0..n], .im = we[n .. 2 * n] };
    check.fill(T, t, n * 13 + 7);
    var none: [1]T = undefined;
    _ = try schur.gees(al, check.io, T, .none, null, n, t, n, w, &none, 1, null);
    _ = try trevc.trevc3(al, check.io, T, .both, .all, null, n, t, n, vl, n, vr, n, n);
    const fb = try al.alloc(F, 3 * n);
    defer al.free(fb);
    const s = fb[0..n];
    const sep = fb[n .. 2 * n];
    const sep2 = fb[2 * n ..];
    const m = try sna.trsna(al, check.io, T, .both, null, n, t, n, vl, n, vr, n, s, sep);
    if (m != n) return fail(T, n, "count", m);
    const select = try al.alloc(bool, n);
    defer al.free(select);
    const tol: F = if (F == f32) 1e-3 else 1e-9;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const pair = !isComplex(T) and k + 1 < n and ops.re(T, t[k + 1 + k * n]) != 0;
        // `trsen` on the eigenvalue (a pair) alone
        @memset(select, false);
        select[k] = true;
        @memcpy(tc, t);
        const r = try trsen_mod.trsen(al, check.io, T, .both, .none, select, n, tc, n, &none, 1, w);
        if (!(sep[k] > 0 and std.math.isFinite(sep[k]))) return fail(T, n, "sep", .{ k, sep[k] });
        if (!(s[k] > 0 and s[k] <= 1 + tol)) return fail(T, n, "s", .{ k, s[k] });
        // `trsen` takes a cluster of all `n` as trivially conditioned, and a
        // pair's numbers are its 2 x 2 block's, not the eigenvalue's
        if (r.selected < n and !pair) {
            const s1 = r.eigenvalue_condition.?;
            const sep1 = r.subspace_separation.?;
            if (@abs(s[k] - s1) > tol * @max(s1, 1)) return fail(T, n, "s against trsen", .{ k, s[k], s1 });
            // both are lower-bound estimates of the same separation
            const ratio = sep[k] / sep1;
            const spread: F = 4 * @as(F, @floatFromInt(n));
            if (ratio > spread or ratio < 1 / spread) return fail(T, n, "sep against trsen", .{ k, sep[k], sep1 });
        }
        if (pair) {
            if (s[k + 1] != s[k] or sep[k + 1] != sep[k]) return fail(T, n, "pair", k);
            k += 1;
        }
    }
    // every other eigenvalue (a pair whole), `sep` alone: the full run's
    @memset(select, false);
    var want: usize = 0;
    var idx: [64]usize = undefined;
    k = 0;
    var odd = false;
    while (k < n) : (k += 1) {
        const pair = !isComplex(T) and k + 1 < n and ops.re(T, t[k + 1 + k * n]) != 0;
        if (odd) {
            select[k] = true;
            idx[want] = k;
            want += 1;
            if (pair) {
                idx[want] = k + 1;
                want += 1;
            }
        }
        odd = !odd;
        if (pair) k += 1;
    }
    const ms = try sna.trsna(al, check.io, T, .eigenvectors, select, n, t, n, &none, 1, &none, 1, s, sep2);
    if (ms != want) return fail(T, n, "selected count", ms);
    for (0..ms) |j| if (sep2[j] != sep[idx[j]]) return fail(T, n, "selected sep", .{ j, sep2[j], sep[idx[j]] });
}

test "trsna: trsen's condition numbers of each eigenvalue alone, a selection's sep the full run's" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_]usize{ 1, 2, 4, 8, 15 }) |n| try case(T, n);
}

test "trsna: short slices" {
    const al = testing.allocator;
    var t = [_]f64{ 1, 0, 2, 3 };
    var v: [4]f64 = undefined;
    var s: [1]f64 = undefined;
    var sep: [2]f64 = undefined;
    try testing.expectError(error.SliceTooShort, sna.trsna(al, check.io, f64, .both, null, 2, &t, 2, &v, 2, &v, 2, &s, &sep));
    try testing.expectError(error.SliceTooShort, sna.trsna(al, check.io, f64, .eigenvectors, null, 2, &t, 2, &v, 2, &v, 2, &s, sep[0..1]));
}
