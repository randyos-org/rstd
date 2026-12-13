//! WebAssembly `gemv` on SIMD128: OpenBLAS `kernel/wasm/gemv_n.c` and
//! `gemv_t.c` (`v0.3.34-794-gdbf2c24c9`), for the core whose `KERNEL` file
//! names them (`WASM128_GENERIC`). The vector steps multiply, then add (no
//! fused form outside relaxed SIMD); the scalar C contracts by the core's
//! flags. `n` streams four columns into contiguous `y`, `t` keeps a sum per
//! column over contiguous `x` (eight columns a step in `sgemv`); any other
//! stride is the reference's scalar loop.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const driver = @import("../driver.zig");

const BlasLong = types.BlasLong;

/// `sgemv`'s kernels, or `dgemv`'s.
pub fn Real(comptime F: type) type {
    const vlen = 16 / @sizeOf(F);
    const V = @Vector(vlen, F);
    const fuse = fma.fuse;
    return struct {
        /// `gemv_n_axpy4` and `gemv_n_axpy1`: `y += t[c]*a_c`, the columns in
        /// turn; the scalar tail's terms chained, then added to `y`.
        fn axpy(comptime k: usize, m: usize, a: [k][*]const F, y: [*]F, t: [k]F) void {
            var vt: [k]V = undefined;
            inline for (0..k) |c| vt[c] = @splat(t[c]);
            var i: usize = 0;
            // the four-vector unroll keeps each vector's order
            while (i + vlen <= m) : (i += vlen) {
                var acc = util.load(V, y + i);
                inline for (0..k) |c| acc += vt[c] * util.load(V, a[c] + i);
                util.store(V, y + i, acc);
            }
            while (i < m) : (i += 1) {
                if (k == 1) {
                    y[i] = fma.madd(fuse, F, t[0], a[0][i], y[i]);
                } else {
                    var s = fma.madd(fuse, F, t[0], a[0][i], t[1] * a[1][i]);
                    inline for (2..k) |c| s = fma.madd(fuse, F, t[c], a[c][i], s);
                    y[i] += s;
                }
            }
        }

        pub fn gemvN(m: BlasLong, cols: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(.c) i32 {
            if (m < 1 or cols < 1 or alpha == 0) return 0;
            const rows: usize = @intCast(m);
            const ld: usize = @intCast(lda);
            if (inc_y == 1) {
                var j: usize = 0;
                var ix: BlasLong = 0;
                while (j + 4 <= cols) : (j += 4) {
                    var t: [4]F = undefined;
                    inline for (0..4) |c| t[c] = alpha * util.at(F, x, ix + @as(BlasLong, c) * inc_x).*;
                    axpy(4, rows, .{ a + j * ld, a + (j + 1) * ld, a + (j + 2) * ld, a + (j + 3) * ld }, y, t);
                    ix += 4 * inc_x;
                }
                while (j < cols) : (j += 1) {
                    axpy(1, rows, .{a + j * ld}, y, .{alpha * util.at(F, x, ix).*});
                    ix += inc_x;
                }
                return 0;
            }
            for (0..@intCast(cols)) |j| {
                const temp = alpha * util.at(F, x, @as(BlasLong, @intCast(j)) * inc_x).*;
                for (0..rows) |i| {
                    const p = util.at(F, y, @as(BlasLong, @intCast(i)) * inc_y);
                    p.* = fma.madd(fuse, F, temp, a[j * ld + i], p.*);
                }
            }
            return 0;
        }

        /// `gemv_hsum`: two lanes added, or four as `(v0 + v2) + (v1 + v3)`.
        inline fn hsum(v: V) F {
            if (vlen == 2) return v[0] + v[1];
            return (v[0] + v[2]) + (v[1] + v[3]);
        }

        /// `gemv_t_{4,8}col`: one sum a column, two vectors a step into it,
        /// then the scalar rows; `gemv_t_1col`'s two sums, added at the end.
        fn dots(comptime k: usize, m: usize, a: [k][*]const F, x: [*]const F, y: [*]F, alpha: F, inc_y: BlasLong) void {
            const split = k == 1;
            var acc: [k]V = @splat(@splat(0));
            var acc1: V = @splat(0);
            var i: usize = 0;
            const n2 = m & ~@as(usize, 2 * vlen - 1);
            while (i < n2) : (i += 2 * vlen) {
                const x0 = util.load(V, x + i);
                const x1 = util.load(V, x + i + vlen);
                inline for (0..k) |c| {
                    acc[c] += util.load(V, a[c] + i) * x0;
                    if (split) acc1 += util.load(V, a[c] + i + vlen) * x1 else acc[c] += util.load(V, a[c] + i + vlen) * x1;
                }
            }
            var t: [k]F = undefined;
            inline for (0..k) |c| t[c] = hsum(if (split) acc[c] + acc1 else acc[c]);
            while (i < m) : (i += 1) {
                inline for (0..k) |c| t[c] = fma.madd(fuse, F, a[c][i], x[i], t[c]);
            }
            inline for (0..k) |c| {
                const p = util.at(F, y, @as(BlasLong, c) * inc_y);
                p.* = fma.madd(fuse, F, alpha, t[c], p.*);
            }
        }

        pub fn gemvT(m: BlasLong, cols: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(.c) i32 {
            if (m < 1 or cols < 1 or alpha == 0) return 0;
            const rows: usize = @intCast(m);
            const ld: usize = @intCast(lda);
            const ncols: usize = @intCast(cols);
            if (inc_x == 1) {
                var j: usize = 0;
                var iy: BlasLong = 0;
                if (F == f32) {
                    while (j + 8 <= ncols) : (j += 8) {
                        var c8: [8][*]const F = undefined;
                        inline for (0..8) |c| c8[c] = a + (j + c) * ld;
                        dots(8, rows, c8, x, driver.off(F, y, iy), alpha, inc_y);
                        iy += 8 * inc_y;
                    }
                }
                while (j + 4 <= ncols) : (j += 4) {
                    dots(4, rows, .{ a + j * ld, a + (j + 1) * ld, a + (j + 2) * ld, a + (j + 3) * ld }, x, driver.off(F, y, iy), alpha, inc_y);
                    iy += 4 * inc_y;
                }
                while (j < ncols) : (j += 1) {
                    dots(1, rows, .{a + j * ld}, x, driver.off(F, y, iy), alpha, inc_y);
                    iy += inc_y;
                }
                return 0;
            }
            for (0..ncols) |j| {
                var temp: F = 0;
                for (0..rows) |i| temp = fma.madd(fuse, F, a[j * ld + i], util.at(F, x, @as(BlasLong, @intCast(i)) * inc_x).*, temp);
                const p = util.at(F, y, @as(BlasLong, @intCast(j)) * inc_y);
                p.* = fma.madd(fuse, F, alpha, temp, p.*);
            }
            return 0;
        }
    };
}
