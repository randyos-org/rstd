//! Tests of the SIMD128 `gemv` ports (`../simd.zig`) against scalar loops
//! that sum as upstream's `kernel/wasm/gemv_n.c` and `gemv_t.c` do, bit for
//! bit, on any machine: every column group, the vector and scalar rows, and
//! the strided paths.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const wasm = @import("../kernel.zig");

const fuse = fma.fuse;

fn madd(comptime F: type, a: F, b: F, c: F) F {
    return fma.madd(fuse, F, a, b, c);
}

/// Element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return &v[@intCast(base + k * inc)];
}

fn vlen(comptime F: type) usize {
    return 16 / @sizeOf(F);
}

/// `y` as `gemv_n.c` sums it: four columns a pass into contiguous `y`, each
/// added in turn on the vector rows and chained on the last; else by column.
fn wantN(comptime F: type, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    if (alpha == 0) return;
    if (incy != 1) {
        for (0..n) |j| {
            const temp = alpha * at(F, x, n, incx, j).*;
            for (0..m) |i| {
                const p = at(F, y, m, incy, i);
                p.* = madd(F, temp, a[j * lda + i], p.*);
            }
        }
        return;
    }
    const vec_rows = m - m % vlen(F);
    var j: usize = 0;
    while (j < n) {
        const w: usize = if (j + 4 <= n) 4 else 1;
        var t: [4]F = undefined;
        for (0..w) |c| t[c] = alpha * at(F, x, n, incx, j + c).*;
        for (0..m) |i| {
            const p = &y[i];
            if (i < vec_rows) {
                for (0..w) |c| p.* = p.* + t[c] * a[(j + c) * lda + i];
            } else if (w == 1) {
                p.* = madd(F, t[0], a[j * lda + i], p.*);
            } else {
                var s = madd(F, t[0], a[j * lda + i], t[1] * a[(j + 1) * lda + i]);
                for (2..4) |c| s = madd(F, t[c], a[(j + c) * lda + i], s);
                p.* += s;
            }
        }
        j += w;
    }
}

/// `gemv_hsum` of `vlen` lanes.
fn hsum(comptime F: type, l: [4]F) F {
    if (vlen(F) == 2) return l[0] + l[1];
    return (l[0] + l[2]) + (l[1] + l[3]);
}

/// `y` as `gemv_t.c` sums it: over contiguous `x`, lane sums per column
/// (two of them for a lone column), then the scalar rows; else by column.
fn wantT(comptime F: type, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    if (alpha == 0) return;
    if (incx != 1) {
        for (0..n) |j| {
            var temp: F = 0;
            for (0..m) |i| temp = madd(F, a[j * lda + i], at(F, x, m, incx, i).*, temp);
            const p = at(F, y, n, incy, j);
            p.* = madd(F, alpha, temp, p.*);
        }
        return;
    }
    const v = vlen(F);
    const n2 = m - m % (2 * v);
    var j: usize = 0;
    while (j < n) {
        const w: usize = if (F == f32 and j + 8 <= n) 8 else if (j + 4 <= n) 4 else 1;
        for (j..j + w) |c| {
            const col = a[c * lda ..];
            var l0: [4]F = @splat(0);
            var l1: [4]F = @splat(0);
            var i: usize = 0;
            while (i < n2) : (i += 2 * v) {
                for (0..v) |q| {
                    l0[q] = l0[q] + col[i + q] * x[i + q];
                    if (w == 1) {
                        l1[q] = l1[q] + col[i + v + q] * x[i + v + q];
                    } else {
                        l0[q] = l0[q] + col[i + v + q] * x[i + v + q];
                    }
                }
            }
            if (w == 1) for (0..v) |q| {
                l0[q] = l0[q] + l1[q];
            };
            var t = hsum(F, l0);
            while (i < m) : (i += 1) t = madd(F, col[i], x[i], t);
            const p = at(F, y, n, incy, c);
            p.* = madd(F, alpha, t, p.*);
        }
        j += w;
    }
}

fn run(comptime F: type, comptime trans: bool, m: usize, n: usize, lda: usize, incx: isize, incy: isize, alpha: F) !void {
    const al = std.testing.allocator;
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
    var scratch: [1]F = undefined;
    check.fillMixed(F, a, m + 2 * n);
    check.fillMixed(F, x, 7 + m);
    check.fillMixed(F, y, 11 + n);
    y[0] = -0.0;
    @memcpy(want, y);
    const xp = if (incx < 0) x.ptr + (lx - 1) * @abs(incx) else x.ptr;
    const yp = if (incy < 0) y.ptr + (ly - 1) * @abs(incy) else y.ptr;
    const k = wasm.Ported.entry(if (F == f32) (if (trans) .sgemv_t else .sgemv_n) else if (trans) .dgemv_t else .dgemv_n);
    _ = k(@intCast(m), @intCast(n), 0, alpha, a.ptr, @intCast(lda), xp, incx, yp, incy, &scratch);
    if (trans) wantT(F, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("wasm gemv {s} {s} m={d} n={d} lda={d} incx={d} incy={d}\n", .{ if (trans) "t" else "n", @typeName(F), m, n, lda, incx, incy });
        return error.TestUnexpectedResult;
    }
}

test "WebAssembly's SIMD128 gemv ports sum as upstream's kernels do, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const rows = [_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 33, 67 };
    const cols = [_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 12, 13, 16, 17, 23 };
    inline for (.{ f32, f64 }) |F| inline for (.{ false, true }) |trans| {
        for (rows) |m| for (cols) |n| {
            try run(F, trans, m, n, m + 3, 1, 1, -1.25);
            try run(F, trans, m, n, m, 1, 1, 0.5);
            for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 }, .{ 1, 2 }, .{ 2, 1 }, .{ -1, 1 } }) |inc| {
                try run(F, trans, m, n, m + 3, inc[0], inc[1], -1.25);
            }
        };
        try run(F, trans, 9, 5, 12, 1, 1, 0);
    };
}
