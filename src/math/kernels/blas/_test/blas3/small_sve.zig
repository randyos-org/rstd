//! Tests of `../../blas3/gemm/small_sve/`: the SVE small kernels match the
//! generic ones bit for bit, around every block edge and pack threshold.

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const types = rstd.math.kernels.blas.types;
const gk = @import("../../blas3/gemm/kernel/__root__.zig");
const small_kernel = @import("../../blas3/gemm/small_kernel.zig");
const small_sve = @import("../../blas3/gemm/small_sve/__root__.zig");
const tile = @import("../../blas3/gemm/small_sve/tile.zig");

const BlasLong = types.BlasLong;

const has_sve = sysinfo.target.cpu.arch == .aarch64 and std.Target.aarch64.featureSetHas(sysinfo.target.cpu.features, .sve);

/// Every SVE kernel of `T` against the generic one on the same operands.
fn checkSame(comptime T: type) !void {
    const Sve = small_sve.Sve(T);
    const Gen = small_kernel.Kernels(T, gk.geometry(T));
    const al = std.testing.allocator;
    const vl = tile.lanes(T);
    const ms = [_]usize{ 1, vl - 1, vl, vl + 1, 2 * vl - 1, 2 * vl, 2 * vl + 1, 3 * vl + 3, 4 * vl + 1 };
    const ns = [_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 12, 13, 17 };
    // past both packs' limits too: `4 k` and `2 vl k` over 16 KiB
    const ks = [_]usize{ 0, 1, 7, 8, 9, 33, 16384 / @sizeOf(T) / 4 + 1 };
    const ld = @max(4 * vl + 3, 19);
    const kmax = ks[ks.len - 1];
    const a = try al.alloc(T, ld * @max(ld, kmax));
    defer al.free(a);
    const b = try al.alloc(T, ld * @max(ld, kmax));
    defer al.free(b);
    const c = try al.alloc(T, ld * ld);
    defer al.free(c);
    const want = try al.alloc(T, ld * ld);
    defer al.free(want);
    const got = try al.alloc(T, ld * ld);
    defer al.free(got);
    var prng: std.Random.DefaultPrng = .init(1315);
    const r = prng.random();
    for (a) |*v| v.* = r.float(T) * 2 - 1;
    for (b) |*v| v.* = r.float(T) * 2 - 1;
    for (c) |*v| v.* = r.float(T) * 2 - 1;
    const lm: BlasLong = @intCast(ld);
    inline for (.{ "nn", "nt", "tn", "tt" }) |op| inline for (.{ false, true }) |b0| {
        const name = "gemm_small_kernel_" ++ (if (b0) "b0_" else "") ++ op;
        const f = @field(Sve, name);
        const g = @field(Gen, name);
        for (ms) |m| for (ns) |n| for (ks) |k| {
            // a depth past `ld` rows makes it the leading dimension
            const lda: BlasLong = if (op[0] == 'n' or k <= ld) lm else @intCast(k);
            const ldb: BlasLong = if (op[1] == 't' or k <= ld) lm else @intCast(k);
            @memcpy(want, c);
            @memcpy(got, c);
            const mm: BlasLong = @intCast(m);
            const nn: BlasLong = @intCast(n);
            const kk: BlasLong = @intCast(k);
            const alpha: T = 0.75;
            const beta: T = -1.25;
            if (b0) {
                _ = g(mm, nn, kk, a.ptr, lda, alpha, b.ptr, ldb, want.ptr, lm);
                _ = f(mm, nn, kk, a.ptr, lda, alpha, b.ptr, ldb, got.ptr, lm);
            } else {
                _ = g(mm, nn, kk, a.ptr, lda, alpha, b.ptr, ldb, beta, want.ptr, lm);
                _ = f(mm, nn, kk, a.ptr, lda, alpha, b.ptr, ldb, beta, got.ptr, lm);
            }
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(want), std.mem.sliceAsBytes(got))) {
                std.debug.print("{s} {s} m={d} n={d} k={d} vl={d}\n", .{ @typeName(T), name, m, n, k, vl });
                return error.TestUnexpectedResult;
            }
        };
    };
}

test "SVE small kernels match the generic ones bit for bit, where the target has SVE" {
    if (!has_sve) return error.SkipZigTest;
    inline for (.{ f32, f64 }) |T| try checkSame(T);
}
