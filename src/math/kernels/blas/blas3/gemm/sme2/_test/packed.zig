//! Tests of the SME2 packed kernel (`../packed.zig`), where this CPU runs
//! SME2 (`../detect.zig`); skipped elsewhere. The kernel's `asm` is built
//! into this test directly, and through `vortexm4`'s vtable.

const std = @import("std");
const sysinfo = @import("builtin");
const blas = @import("../../../../__root__.zig");
const check = @import("../../../../_test/check.zig");
const kpack = @import("../../kernel/pack.zig");
const detect = @import("../detect.zig");
const packed_ = @import("../packed.zig");
const job = @import("../job.zig");

/// `C` after the kernel on `A` (`m x k`, its rows stored as columns of `at`,
/// leading dimension `k`) and `B` (`k x n`, leading dimension `k`), packed
/// as the `gemm` copies pack them, against the exact sums.
fn case(comptime F: type, m: usize, n: usize, k: usize, alpha: F) !void {
    const K = packed_.Packed(F);
    const al = std.testing.allocator;
    const ldc = m + 3;
    const at = try al.alloc(F, @max(1, m * k));
    defer al.free(at);
    const b = try al.alloc(F, @max(1, k * n));
    defer al.free(b);
    const sa = try al.alloc(F, @max(1, m * k));
    defer al.free(sa);
    const sb = try al.alloc(F, @max(1, k * n));
    defer al.free(sb);
    const c = try al.alloc(F, ldc * n);
    defer al.free(c);
    const c0 = try al.alloc(F, ldc * n);
    defer al.free(c0);
    check.fillSeq(F, at, m + 2 * k);
    check.fillSeq(F, b, n + 3 * k);
    check.fillSeq(F, c0, m + n);
    kpack.pack(F, K.unroll_m, false, @intCast(k), @intCast(m), at.ptr, @intCast(@max(1, k)), sa.ptr);
    kpack.pack(F, K.unroll_n, false, @intCast(k), @intCast(n), b.ptr, @intCast(@max(1, k)), sb.ptr);
    @memcpy(c, c0);
    K.gemm(m, n, k, alpha, sa.ptr, sb.ptr, c.ptr, ldc);
    for (0..n) |j| for (0..m) |i| {
        var sum: f64 = 0;
        for (0..k) |l| sum += @as(f64, at[l + i * k]) * b[l + j * k];
        const old: f64 = c0[i + j * ldc];
        const want: f64 = if (k == 0) old else old + alpha * sum;
        const got = c[i + j * ldc];
        if (got != want) {
            std.debug.print("sme2 packed {s} m={d} n={d} k={d} alpha={d} at ({d},{d}): {d} not {d}\n", .{ @typeName(F), m, n, k, alpha, i, j, got, want });
            return error.TestUnexpectedResult;
        }
    };
    // the padding rows untouched
    for (0..n) |j| for (m..ldc) |i| try std.testing.expectEqual(c0[i + j * ldc], c[i + j * ldc]);
}

test "the SME2 packed kernel is exact on integer operands at every panel edge" {
    if (comptime sysinfo.target.cpu.arch != .aarch64) return error.SkipZigTest;
    if (!detect.usable()) return error.SkipZigTest;
    inline for (.{ f32, f64 }) |F| {
        const vl = job.Shape(F).vl;
        const rows = [_]usize{ 1, 3, vl - 1, vl, vl + 1, 2 * vl + 5, 63, 64, 65, 100, 130 };
        const cols = [_]usize{ 1, 2, 5, vl - 1, vl, vl + 3, 3 * vl + 7 };
        // depths past the four-step loop's edges
        for (rows, 0..) |m, mi| for (cols, 0..) |n, ni| for ([_]usize{ 0, 1, 3, 4, 7, 37 }, 0..) |k, ki| {
            if ((mi + ni + ki) % 2 != 0) continue;
            for ([_]F{ 1, -1, 0.75 }) |alpha| try case(F, m, n, k, alpha);
        };
    }
}

test "vortexm4's real level-3 kernels are on the SME2 tile" {
    if (comptime sysinfo.target.cpu.arch != .aarch64) return error.SkipZigTest;
    const vt = blas.cpu.vtableFromCoreType(.vortexm4);
    if (vt.sme_sgemm_kernel == null) return error.SkipZigTest;
    try std.testing.expect(vt.sgemm_unroll_m == 64 and vt.sgemm_unroll_n == 16);
    try std.testing.expect(vt.dgemm_unroll_m == 64 and vt.dgemm_unroll_n == 8);
}

test "vortexm4's small-order table has the NEON tile and param.h's other blocking" {
    if (comptime sysinfo.target.cpu.arch != .aarch64) return error.SkipZigTest;
    const vt = blas.cpu.vtableFromCoreType(.vortexm4);
    if (vt.sme_sgemm_kernel == null) return error.SkipZigTest;
    const small = blas.cpu.smallOrderVtable(.vortexm4, &vt) orelse return error.TestUnexpectedResult;
    try std.testing.expect(small.sgemm_unroll_m < 64 and small.dgemm_unroll_m < 64);
    try std.testing.expect(small.sgemm_p == 512 and small.sgemm_q == 1024 and small.dgemm_p == 256 and small.dgemm_q == 512);
    try std.testing.expect(small.sgemm_kernel != vt.sgemm_kernel and small.dtrsm_kernel_LN != vt.dtrsm_kernel_LN);
    // complex keeps its table
    try std.testing.expect(small.cgemm_unroll_m == vt.cgemm_unroll_m and small.zgemm_p == vt.zgemm_p and small.zgemm_kernel_n == vt.zgemm_kernel_n);
    // the selected core's: small calls take it, large ones not
    if (blas.coreType() != .vortexm4) return;
    try std.testing.expect(blas.tableFor(f64, .trsm, 64, 64, 64) != blas.tableFor(f64, .trsm, 1024, 1024, 1024));
    try std.testing.expect(blas.tableFor(f64, .symm, 64, 64, 64) == blas.vtable());
}
