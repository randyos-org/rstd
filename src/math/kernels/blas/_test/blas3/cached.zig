//! Level 3 with its scratch from a `ScratchCache` (issue #1481): the plain
//! call's bits at 1 to 9 workers, on reused blocks that still hold the last
//! call's data, and the public `*With` forms against the plain ones.

const std = @import("std");
const rstd = @import("rstd");
const blas = rstd.math.kernels.blas;
const driver = @import("../../blas3/driver/__root__.zig");
const triangular = @import("../../blas3/triangular/__root__.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;
const apple_accel = @import("../../apple_accel/__root__.zig");
const test_io = @import("../io.zig");
const check = @import("../check.zig");
const bitwise = @import("../bitwise.zig");
const guard = @import("../guard.zig");
const threaded = @import("threaded/__root__.zig");

const Io = std.Io;
const testing = std.testing;
const Blocking = driver.Blocking;
const fill = check.fillMixed;
const scalar = check.val;
const sameBits = bitwise.sameBits;

fn shrink(comptime T: type, x: T, s: f64) T {
    return if (comptime check.isComplex(T)) scalar(T, @as(f64, x.re) * s, @as(f64, x.im) * s) else x * @as(T, @floatCast(s));
}

fn differs(comptime T: type, what: []const u8, w: usize) error{TestUnexpectedResult} {
    std.debug.print("{s} {s}: cached differs at {d} workers\n", .{ @typeName(T), what, w });
    return error.TestUnexpectedResult;
}

/// `gemm` past every block edge, cached at 1 to 9 workers, twice each.
fn gemmCached(comptime T: type, io: Io) !void {
    const al = testing.allocator;
    const vt = threaded.shrunk(T);
    const blk = Blocking.of(T, &vt);
    const m = 9 * blk.um + 5;
    const n = 2 * blk.r + 3;
    const k = 2 * blk.q + 3;
    const a = try al.alloc(T, m * k);
    defer al.free(a);
    const b = try al.alloc(T, k * n);
    defer al.free(b);
    const c0 = try al.alloc(T, m * n);
    defer al.free(c0);
    const want = try al.alloc(T, m * n);
    defer al.free(want);
    const got = try al.alloc(T, m * n);
    defer al.free(got);
    fill(T, a, 3);
    fill(T, b, 5);
    fill(T, c0, 7);
    const alpha = scalar(T, -0.75, 0.25);
    const beta = scalar(T, 0.5, -0.125);
    var poison: guard.Poison = .{ .child = al };
    const pa = poison.allocator();
    var cache: ScratchCache = .init(pa);
    defer cache.deinit();
    @memcpy(want, c0);
    try driver.gemm(pa, Io.failing, T, &vt, false, true, .of(false, false), m, n, k, alpha, a.ptr, m, b.ptr, n, beta, want.ptr, m, 1);
    for (1..10) |w| for (0..2) |_| {
        @memcpy(got, c0);
        try driver.gemm(cache.allocator(), io, T, &vt, false, true, .of(false, false), m, n, k, alpha, a.ptr, m, b.ptr, n, beta, got.ptr, m, @intCast(w));
        if (!sameBits(T, want, got)) return differs(T, "gemm", w);
    };
    try testing.expect(cache.kept() > 0);
}

/// `trmm` and `trsm` on both sides, cached at 1 to 9 workers, twice each.
fn triCached(comptime T: type, io: Io) !void {
    const al = testing.allocator;
    const vt = threaded.shrunk(T);
    const blk = Blocking.of(T, &vt);
    const m = 2 * blk.p + blk.um + 1;
    const n = 2 * blk.r + 3;
    const na = @max(m, n);
    const a = try al.alloc(T, na * na);
    defer al.free(a);
    const b0 = try al.alloc(T, m * n);
    defer al.free(b0);
    const want = try al.alloc(T, m * n);
    defer al.free(want);
    const got = try al.alloc(T, m * n);
    defer al.free(got);
    // small off the diagonal, so `trsm` stays finite
    fill(T, a, 11);
    for (a) |*x| x.* = shrink(T, x.*, 1.0 / @as(f64, @floatFromInt(na)));
    fill(T, b0, 13);
    const alpha = scalar(T, 1.5, -0.5);
    var poison: guard.Poison = .{ .child = al };
    const pa = poison.allocator();
    var cache: ScratchCache = .init(pa);
    defer cache.deinit();
    inline for (.{ false, true }) |solve| for ([_]bool{ true, false }) |left| {
        const lda = if (left) m else n;
        @memcpy(want, b0);
        try triangular.triangularWith(pa, Io.failing, T, &vt, solve, left, true, false, false, true, m, n, alpha, a.ptr, lda, want.ptr, m, 1, .auto);
        for (1..10) |w| for (0..2) |_| {
            @memcpy(got, b0);
            try triangular.triangularWith(cache.allocator(), io, T, &vt, solve, left, true, false, false, true, m, n, alpha, a.ptr, lda, got.ptr, m, @intCast(w), .auto);
            if (!sameBits(T, want, got)) return differs(T, if (solve) "trsm" else "trmm", w);
        };
    };
    try testing.expect(cache.kept() > 0);
}

fn eachType(_: void, io: Io) !void {
    inline for (threaded.precisions) |T| {
        try gemmCached(T, io);
        try triCached(T, io);
    }
}

test "cached level 3 gives the plain call's bits at 1 to 9 workers, on every Io" {
    try test_io.eachTestIo({}, eachType);
}

test "the public *With forms give the plain forms' bits and keep their scratch" {
    const al = testing.allocator;
    const n = 96;
    var a: [n * n]f64 = undefined;
    var b: [n * n]f64 = undefined;
    var c1: [n * n]f64 = undefined;
    fill(f64, &a, 1);
    fill(f64, &b, 2);
    fill(f64, &c1, 3);
    for (0..n) |i| a[i + i * n] = n;
    var c2 = c1;
    // rstd's own path: on arm64 macOS these go to Accelerate, with no scratch
    _ = blas.vtable();
    const was = apple_accel.routing();
    defer _ = apple_accel.route(was);
    _ = apple_accel.route(false);
    var cache: ScratchCache = .init(al);
    defer cache.deinit();
    for (0..2) |_| {
        try blas.gemm(al, check.io, f64, .n, .t, n, n, n, 1.5, &a, n, &b, n, 0.5, &c1, n);
        try blas.gemmWith(&cache, check.io, f64, .n, .t, n, n, n, 1.5, &a, n, &b, n, 0.5, &c2, n);
        try blas.trsm(al, check.io, f64, .l, .u, .n, .n, n, n, 0.5, &a, n, &c1, n);
        try blas.trsmWith(&cache, check.io, f64, .l, .u, .n, .n, n, n, 0.5, &a, n, &c2, n);
        try blas.syrk(al, check.io, f64, .l, .t, n, n, 0.25, &b, n, 1, &c1, n);
        try blas.syrkWith(&cache, check.io, f64, .l, .t, n, n, 0.25, &b, n, 1, &c2, n);
        try testing.expect(sameBits(f64, &c1, &c2));
    }
    try testing.expect(cache.kept() > 0);
}
