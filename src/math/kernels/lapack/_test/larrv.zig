//! Tests: `larrv` (#1021) on `larre`'s representations: `T z = λ z` and
//! `Zᴴ Z = I` within `dstt22.f`-style ratios under `sep.in`'s 60, real and
//! complex `Z`, random, split, graded and Wilkinson matrices (whose close
//! pairs take child representations).

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const fixtures = @import("stebz.zig");
const relative = @import("../larrr.zig");
const roots = @import("../larre.zig");
const vectors = @import("../larrv.zig");

const testing = std.testing;
const Kind = fixtures.Kind;
const Float = types.Float;

/// `sep.in`'s `THRESH`.
const thresh = 60;

/// The ratios' bound over `F`: `thresh`, doubled for `f80` off x86 and on
/// UEFI, whose division is compiler-rt's `__divxf3` (on x86_64-uefi too, not
/// `fdiv`), an ulp off on one quotient in five (issue #1061).
pub fn bound(comptime F: type) F {
    const soft_div = !sysinfo.target.cpu.arch.isX86() or sysinfo.target.os.tag == .uefi;
    return if (F == f80 and soft_div) 2 * thresh else thresh;
}

fn re(comptime T: type, x: T) Float(T) {
    return if (comptime types.isComplex(T)) x.re else x;
}

fn im(comptime T: type, x: T) Float(T) {
    return if (comptime types.isComplex(T)) x.im else 0;
}

/// `dstt22.f`'s ratios for `count` eigenpairs of `T` (`d`, `e`) in `w` and
/// `z` (`ldz`): `max ‖T z - λ z‖ / (n ulp ‖T‖)` and `max |Zᴴ Z - I| / (n ulp)`.
pub fn ratios(comptime T: type, d: []const Float(T), e: []const Float(T), w: []const Float(T), z: []const T, ldz: usize, count: usize) [2]Float(T) {
    const F = Float(T);
    const n = d.len;
    const ulp = std.math.floatEps(F);
    var tnrm: F = 0;
    for (0..n) |i| tnrm = @max(tnrm, @abs(d[i]) + (if (i > 0) @abs(e[i - 1]) else 0) + (if (i + 1 < n) @abs(e[i]) else 0));
    tnrm = @max(tnrm, std.math.floatMin(F));
    const nf: F = @floatFromInt(n);
    var res: F = 0;
    var orth: F = 0;
    for (0..count) |k| {
        const zk = z[k * ldz ..][0..n];
        for (0..n) |i| {
            // both parts: a complex `Z` holds real vectors
            for ([_]bool{ false, true }) |imag| {
                const at = struct {
                    fn f(v: []const T, j: usize, part: bool) F {
                        return if (part) im(T, v[j]) else re(T, v[j]);
                    }
                }.f;
                var r = (d[i] - w[k]) * at(zk, i, imag);
                if (i > 0) r += e[i - 1] * at(zk, i - 1, imag);
                if (i + 1 < n) r += e[i] * at(zk, i + 1, imag);
                res = @max(res, @abs(r));
            }
        }
        for (0..count) |j| {
            const zj = z[j * ldz ..][0..n];
            var sr: F = 0;
            var si: F = 0;
            for (zk, zj) |a, b| {
                sr += re(T, a) * re(T, b) + im(T, a) * im(T, b);
                si += re(T, a) * im(T, b) - im(T, a) * re(T, b);
            }
            if (j == k) sr -= 1;
            orth = @max(orth, @abs(sr), @abs(si));
        }
    }
    return .{ res / (nf * ulp * tnrm), orth / (nf * ulp) };
}

fn fail(comptime T: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("larrv {s} {t} n {d}: {s} {any}\n", .{ @typeName(T), kind, n, what, value });
    return error.TestUnexpectedResult;
}

fn case(comptime T: type, kind: Kind, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 12 * n);
    defer al.free(fbuf);
    const d0 = fbuf[0..n];
    const e0 = fbuf[n..][0 .. n - 1];
    const d = fbuf[2 * n ..][0..n];
    const e = fbuf[3 * n ..][0..n];
    const e2 = fbuf[4 * n ..][0..n];
    const w = fbuf[5 * n ..][0..n];
    const werr = fbuf[6 * n ..][0..n];
    const wgap = fbuf[7 * n ..][0..n];
    const gers = fbuf[8 * n ..][0 .. 2 * n];
    const ubuf = try al.alloc(usize, 3 * n);
    defer al.free(ubuf);
    const isplit = ubuf[0..n];
    const iblock = ubuf[n..][0..n];
    const indexw = ubuf[2 * n ..][0..n];
    const z = try al.alloc(T, n * n);
    defer al.free(z);
    const isuppz = try al.alloc([2]usize, n);
    defer al.free(isuppz);
    fixtures.tridiagonal(F, kind, d0, e0);
    @memcpy(d, d0);
    @memcpy(e[0 .. n - 1], e0);
    for (e2[0 .. n - 1], e0) |*s, x| s.* = x * x;
    const eps = std.math.floatEps(F);
    // `dstemr.f`'s tolerances and split threshold
    const rtol1 = @sqrt(eps);
    const rtol2 = @max(@sqrt(eps) * 5.0e-3, 4 * eps);
    const spltol = if (relative.larrr(F, d0, e0)) eps else -eps;
    const r = try roots.larre(al, F, .all, d, e, e2, rtol1, rtol2, spltol, isplit, w, werr, wgap, iblock, indexw, gers);
    try vectors.larrv(al, T, r.vl, d, e, r.pivmin, isplit[0..r.blocks], r.count, 1.0e-3, rtol1, rtol2, w, werr, wgap, iblock, indexw, gers, z, n, isuppz);
    const q = ratios(T, d0, e0, w, z, n, r.count);
    if (!(q[0] < bound(F) and q[1] < bound(F))) return fail(T, kind, n, "ratios", q);
    // the support holds every nonzero
    for (0..r.count) |k| for (0..n) |i| {
        if ((i < isuppz[k][0] or i > isuppz[k][1]) and (re(T, z[i + k * n]) != 0 or im(T, z[i + k * n]) != 0)) return fail(T, kind, n, "support", .{ k, i });
    };
}

test "larrv: eigenvectors from larre's representations, residual and orthogonality, every type" {
    inline for (lcheck.test_types) |T| {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 2, 5, 23, 60 }) |n| try case(T, kind, n);
    }
}
