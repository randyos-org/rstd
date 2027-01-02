//! Tests of `vortexm4`'s SME2 `gemv` kernels (`../n.zig`, `../t.zig`) against
//! scalar loops that sum as they promise, bit for bit, on both sides of the
//! SME2 thresholds; skipped where the `vortexm4` object is not linked. Where
//! the CPU runs no SME2, only the fallbacks run; a threaded call's chunk
//! takes the fallback (issue #1050), as does a call between LAPACK's own
//! vector work (issue #1467).

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const blas = rstd.math.kernels.blas;
const Vtable = rstd.math.kernels.blas.Vtable;
const registry = @import("../../../../registry.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const job = @import("../../../../blas3/gemm/sme2/job.zig");
const gemv_chunk = @import("../../chunk.zig");

const BlasLong = types.BlasLong;

/// `vortexm4`'s vtable where its object is linked and has these kernels.
fn vortexm4() ?Vtable {
    if (comptime sysinfo.target.cpu.arch != .aarch64) return null;
    if (!registry.isLinked(.vortexm4) or !blas.cpu.arch.canRun(.vortexm4)) return null;
    return blas.cpu.vtableFromCoreType(.vortexm4);
}

/// Element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return &v[@intCast(base + k * inc)];
}

/// `y_i` as `n.zig` sums it: one fused chain over the columns, `alpha x_j` first.
fn wantN(comptime F: type, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    for (0..n) |j| {
        const t = alpha * at(F, x, n, incx, j).*;
        for (0..m) |i| {
            const p = at(F, y, m, incy, i);
            p.* = @mulAdd(F, a[i + j * lda], t, p.*);
        }
    }
}

/// `y_j` as `t.zig` sums it: `vl` lanes of fused chains over the rows,
/// padded to whole groups of `4 vl` rows, then `gvt_reduce`'s tree.
fn wantT(comptime F: type, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const vl = job.Shape(F).vl;
    const padded = (m + 4 * vl - 1) / (4 * vl) * (4 * vl);
    for (0..n) |j| {
        var l: [vl]F = @splat(0);
        for (0..padded) |i| {
            const av: F = if (i < m) a[i + j * lda] else 0;
            const xv: F = if (i < m) at(F, x, m, incx, i).* else 0;
            l[i % vl] = @mulAdd(F, av, xv, l[i % vl]);
        }
        const zero: F = 0;
        const s = struct {
            fn four(v: [vl]F, k: usize) F {
                return (v[k] + v[k + 1]) + (v[k + 2] + v[k + 3]);
            }
        };
        const sum = if (vl == 8) (zero + s.four(l, 0)) + s.four(l, 4) else ((zero + s.four(l, 0)) + s.four(l, 8)) + ((zero + s.four(l, 4)) + s.four(l, 12));
        const p = at(F, y, n, incy, j);
        p.* = @mulAdd(F, sum, alpha, p.*);
    }
}

fn run(comptime F: type, vt: *const Vtable, trans: bool, m: usize, n: usize, incx: isize, incy: isize) !void {
    return runAs(F, vt, 0, trans, m, n, incx, incy);
}

/// `run` with the kernel's `dummy1` `chunk`.
fn runAs(comptime F: type, vt: *const Vtable, chunk: BlasLong, trans: bool, m: usize, n: usize, incx: isize, incy: isize) !void {
    const al = std.testing.allocator;
    const lda = m + 3;
    const lx = if (trans) m else n;
    const ly = if (trans) n else m;
    const a = try al.alloc(F, lda * n);
    defer al.free(a);
    const x = try al.alloc(F, lx * @abs(incx));
    defer al.free(x);
    const y = try al.alloc(F, ly * @abs(incy));
    defer al.free(y);
    const want = try al.alloc(F, y.len);
    defer al.free(want);
    const buf = try al.alloc(F, m + n + 64);
    defer al.free(buf);
    check.fill(F, a, m + 2 * n);
    check.fill(F, x, 7 + m);
    check.fill(F, y, 11 + n);
    // a negative zero where the trees and chains would lose its sign
    y[0] = -0.0;
    @memcpy(want, y);
    const alpha: F = -1.25;
    const xp = if (incx < 0) x.ptr + (lx - 1) * @abs(incx) else x.ptr;
    const yp = if (incy < 0) y.ptr + (ly - 1) * @abs(incy) else y.ptr;
    const k = (if (F == f32) (if (trans) vt.sgemv_t else vt.sgemv_n) else if (trans) vt.dgemv_t else vt.dgemv_n).?;
    _ = k(@intCast(m), @intCast(n), chunk, alpha, a.ptr, @intCast(lda), xp, incx, yp, incy, buf.ptr);
    if (trans) wantT(F, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("sme2 gemv {s} {s} m={d} n={d} incx={d} incy={d}\n", .{ if (trans) "t" else "n", @typeName(F), m, n, incx, incy });
        return error.TestUnexpectedResult;
    }
}

test "vortexm4's gemv sums as its SME2 tile does, on every path" {
    const vt = vortexm4() orelse return error.SkipZigTest;
    inline for (.{ f32, f64 }) |F| {
        const vl = job.Shape(F).vl;
        // around the thresholds, a group, a ZA block of `y`, and their tails
        const rows = [_]usize{ 1, 15, 16, 17, 47, 48, 63, 4 * vl, 4 * vl + 1, 100, 64 * vl - 1, 64 * vl, 64 * vl + 5, 128 * vl + 4 * vl + 3 };
        const cols = [_]usize{ 1, 2, 3, 4, 5, 15, 16, 17, 33, 70 };
        for ([_]bool{ false, true }) |trans| for (rows) |m| for (cols) |n| {
            try run(F, &vt, trans, m, n, 1, 1);
        };
        for ([_]bool{ false, true }) |trans| for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 } }) |inc| {
            try run(F, &vt, trans, 64 * vl + 5, 37, inc[0], inc[1]);
            try run(F, &vt, trans, 33, 7, inc[0], inc[1]);
        };
    }
}

test "vortexm4's gemv sums alike off the SME unit: a threaded chunk, a call between" {
    const vt = vortexm4() orelse return error.SkipZigTest;
    inline for (.{ f32, f64 }) |F| {
        const vl = job.Shape(F).vl;
        for ([_]BlasLong{ gemv_chunk.threaded, gemv_chunk.between }) |chunk| for ([_]bool{ false, true }) |trans| for ([_]usize{ 48, 64 * vl + 5 }) |m| for ([_]usize{ 16, 37 }) |n| {
            try runAs(F, &vt, chunk, trans, m, n, 1, 1);
        };
    }
}
