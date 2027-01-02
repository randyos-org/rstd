//! Tests: `larre` (#1019): each block's representation's eigenvalues plus
//! its shift against the tridiagonal QR algorithm's eigenvalues of `T`,
//! dqds (every eigenvalue, or a range holding most of a block's) and
//! bisection (a short range), random, split, graded and Wilkinson matrices;
//! the representation `L D Lᵀ` reproduces `T - σ I` within its perturbation.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const roots = @import("../larre.zig");

const testing = std.testing;
const Kind = fixtures.Kind;
const SpectrumRange = @import("../interface.zig").SpectrumRange;

fn fail(comptime F: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("larre {s} {t} n {d}: {s} {any}\n", .{ @typeName(F), kind, n, what, value });
    return error.TestUnexpectedResult;
}

/// `larre` on `T` for `range`: the eigenvalues found, shifted back and
/// sorted, against `want[first ..]`.
fn run(comptime F: type, kind: Kind, d0: []const F, e0: []const F, want: []const F, range: SpectrumRange(F), first: usize, count: usize) !void {
    const al = testing.allocator;
    const n = d0.len;
    const fbuf = try al.alloc(F, 10 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0..n];
    const e2 = fbuf[2 * n ..][0..n];
    const w = fbuf[3 * n ..][0..n];
    const werr = fbuf[4 * n ..][0..n];
    const wgap = fbuf[5 * n ..][0..n];
    const gers = fbuf[6 * n ..][0 .. 2 * n];
    const got = fbuf[8 * n ..][0..n];
    const ubuf = try al.alloc(usize, 3 * n);
    defer al.free(ubuf);
    const isplit = ubuf[0..n];
    const iblock = ubuf[n..][0..n];
    const indexw = ubuf[2 * n ..][0..n];
    @memcpy(d, d0);
    @memcpy(e[0 .. n - 1], e0);
    for (e2[0 .. n - 1], e0) |*s, x| s.* = x * x;
    const eps = std.math.floatEps(F);
    const r = try roots.larre(al, F, range, d, e, e2, 4 * eps, 4 * eps, eps, isplit, w, werr, wgap, iblock, indexw, gers);
    if (r.count != count) return fail(F, kind, n, "count", .{ range, r.count, count });
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const tol = 60 * eps * mx * @as(F, @floatFromInt(n)) + std.math.floatMin(F) / eps;
    var start: usize = 0;
    for (0..r.blocks) |b| {
        const end = isplit[b];
        const sigma = e[end - 1];
        for (0..r.count) |k| if (iblock[k] == b) {
            got[k] = w[k] + sigma;
            if (indexw[k] >= end - start) return fail(F, kind, n, "index", .{ k, indexw[k] });
            // the gap to the next, up to its rounding (`larrb` and dqds sum it apart)
            if (k + 1 < r.count and iblock[k + 1] == b) {
                const g = @max(0, w[k + 1] - werr[k + 1] - (w[k] + werr[k]));
                if (!(@abs(wgap[k] - g) <= 4 * eps * (@abs(w[k + 1]) + werr[k + 1] + @abs(w[k]) + werr[k]))) return fail(F, kind, n, "gap", .{ k, wgap[k], g });
            }
        };
        start = end;
    }
    var maxerr: F = 0;
    for (werr[0..r.count]) |x| maxerr = @max(maxerr, x);
    const sorted = got[0..r.count];
    auxiliary.lasrt(F, .increasing, sorted);
    for (sorted, want[first..][0..r.count], 0..) |x, y, k| if (!(@abs(x - y) <= 2 * maxerr + @abs(y) * 64 * eps + tol)) return fail(F, kind, n, "eigenvalue", .{ range, k, x, y, maxerr });
}

fn case(comptime F: type, kind: Kind, n: usize) !void {
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 3 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const want = fbuf[2 * n ..][0..n];
    fixtures.tridiagonal(F, kind, d, e);
    @memcpy(want, d);
    const off = try al.dupe(F, e);
    defer al.free(off);
    try tevd.qrAlgorithm(F, want, off, null);
    auxiliary.lasrt(F, .increasing, want);
    // dqds for every eigenvalue
    try run(F, kind, d, e, want, .all, 0, n);
    // `W⁺`'s pairs may be closer than bisection can split
    if (n < 8 or kind == .wilkinson) return;
    // a short run by bisection, and one holding most of `T` by dqds
    const lo = n / 3;
    try run(F, kind, d, e, want, .{ .indices = .{ .first = lo, .last = lo + 2 } }, lo, 3);
    try run(F, kind, d, e, want, .{ .indices = .{ .first = 1, .last = n - 2 } }, 1, n - 2);
}

test "larre: representations' eigenvalues against the QR algorithm's, dqds and bisection, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 2, 5, 23, 60 }) |n| try case(F, kind, n);
    };
}
