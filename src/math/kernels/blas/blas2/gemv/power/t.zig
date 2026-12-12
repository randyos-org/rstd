//! POWER8 to 10's real `gemv_t` kernels: `kernel/power/sgemv_t.c`,
//! `dgemv_t.c` and `dgemv_t_power10.c` (`v0.3.34-794-gdbf2c24c9`). Their
//! driver is POWER's own, its last rows `../driver_real.zig`'s; `alpha`
//! scales each column's sum, not `x`.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const driver = @import("../driver.zig");
const real = @import("../driver_real.zig");

const BlasLong = types.BlasLong;
const off = driver.off;

/// Column `c` of `A`, `lda` apart from `ap`.
inline fn col(comptime F: type, ap: [*]F, lda: BlasLong, c: usize) [*]F {
    return ap + c * @as(usize, @intCast(lda));
}

/// `sgemv_t.c`'s AltiVec blocks, contracted by the core's flags: a sum of
/// four lanes per column, `x*a` fused into it.
pub fn Single(comptime fuse: bool) type {
    const V = @Vector(4, f32);
    return struct {
        fn sums(comptime k: usize, n: BlasLong, lda: BlasLong, ap: [*]f32, x: [*]f32) [k]V {
            var t: [k]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < n) : (i += 4) {
                const vx = util.load(V, x + i);
                inline for (0..k) |c| t[c] = fma.madd(fuse, V, vx, util.load(V, col(f32, ap, lda, c) + i), t[c]);
            }
            return t;
        }

        /// `4x8` and `4x4`: the sums transposed (`vec_mergeh`, `vec_mergel`)
        /// and added as `l0 + ((l1 + l2) + l3)`, then `y += alpha*sum`.
        fn block(comptime k: usize, n: BlasLong, lda: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: f32) void {
            const t = sums(k, n, lda, ap, x);
            inline for (0..k / 4) |g| {
                var s: V = undefined;
                inline for (0..4) |j| {
                    const v = t[4 * g + j];
                    s[j] = v[0] + ((v[1] + v[2]) + v[3]);
                }
                util.store(V, y + 4 * g, fma.madd(fuse, V, @splat(alpha), s, util.load(V, y + 4 * g)));
            }
        }

        pub fn k4x8(n: BlasLong, lda: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: f32) void {
            block(8, n, lda, ap, x, y, alpha);
        }

        pub fn k4x4(n: BlasLong, lda: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: f32) void {
            block(4, n, lda, ap, x, y, alpha);
        }

        /// `4x2` and `4x1`: the lanes added in order into `y` at its stride.
        pub fn k4x2(n: BlasLong, lda: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: f32, inc_y: BlasLong) void {
            const t = sums(2, n, lda, ap, x);
            inline for (0..2) |c| {
                const p = off(f32, y, @as(BlasLong, c) * inc_y);
                p[0] = fma.madd(fuse, f32, alpha, ((t[c][0] + t[c][1]) + t[c][2]) + t[c][3], p[0]);
            }
        }

        pub fn k4x1(n: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: f32) void {
            const t = sums(1, n, 0, ap, x)[0];
            y[0] = fma.madd(fuse, f32, alpha, ((t[0] + t[1]) + t[2]) + t[3], y[0]);
        }
    };
}

/// `dgemv_t.c`'s blocks (`dgemv_t_power10.c`'s alike): the `4x8` one sum of
/// two lanes per column, fused (POWER8's assembly, POWER10's `vec_madd`);
/// the AltiVec `4x4`, `4x2` and `4x1` contracted by the core's flags.
/// `power10` adds the `4x8`'s sums to `y` in C, by the flags too.
pub fn Double(comptime fuse: bool, comptime power10: bool) type {
    const V = @Vector(2, f64);
    return struct {
        pub fn k4x8(n: BlasLong, lda: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64, alpha: f64) void {
            var t: [8]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < n) : (i += 2) {
                const vx = util.load(V, x + i);
                inline for (0..8) |c| t[c] = @mulAdd(V, vx, util.load(V, col(f64, ap, lda, c) + i), t[c]);
            }
            inline for (0..8) |c| {
                const s = t[c][0] + t[c][1];
                y[c] = if (power10) fma.madd(fuse, f64, alpha, s, y[c]) else @mulAdd(f64, alpha, s, y[c]);
            }
        }

        /// `4x4`: two sums per column, of the step's first and second vector.
        pub fn k4x4(n: BlasLong, lda: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64, alpha: f64) void {
            var t: [2][4]V = @splat(@splat(@splat(0)));
            var i: usize = 0;
            while (i < n) : (i += 4) {
                inline for (0..2) |h| {
                    const vx = util.load(V, x + i + 2 * h);
                    inline for (0..4) |c| t[h][c] = fma.madd(fuse, V, vx, util.load(V, col(f64, ap, lda, c) + i + 2 * h), t[h][c]);
                }
            }
            inline for (0..4) |c| {
                const v = t[0][c] + t[1][c];
                y[c] = fma.madd(fuse, f64, alpha, v[0] + v[1], y[c]);
            }
        }

        /// One column's sum for `4x2` and `4x1`: a step's two products added
        /// to it as one.
        fn column(n: BlasLong, a: [*]f64, x: [*]f64) f64 {
            var t: V = @splat(0);
            var i: usize = 0;
            while (i < n) : (i += 4) {
                t += fma.madd(fuse, V, util.load(V, x + i), util.load(V, a + i), util.load(V, x + i + 2) * util.load(V, a + i + 2));
            }
            return t[0] + t[1];
        }

        pub fn k4x2(n: BlasLong, lda: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64, alpha: f64, inc_y: BlasLong) void {
            inline for (0..2) |c| {
                const p = off(f64, y, @as(BlasLong, c) * inc_y);
                p[0] = fma.madd(fuse, f64, alpha, column(n, col(f64, ap, lda, c), x), p[0]);
            }
        }

        pub fn k4x1(n: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64, alpha: f64) void {
            y[0] = fma.madd(fuse, f64, alpha, column(n, ap, x), y[0]);
        }
    };
}

/// The driver of `F` around blocks `B`: eight columns a step, into a
/// contiguous `y`, else into a zeroed buffer then added to `y`; four through
/// the buffer; two and one into `y` at its stride. `NBMAX` rows a block.
pub fn GemvT(comptime F: type, comptime B: type, comptime fuse: bool) type {
    const nb_max: BlasLong = if (F == f32) 2048 else 1024;
    return struct {
        /// `y` (stride `inc`) plus the first `k` of `buf`, as the driver adds them.
        inline fn add(comptime k: usize, buf: *const [8]F, y: *[*]F, inc: BlasLong) void {
            inline for (0..k) |j| {
                y.*[0] += buf[j];
                y.* = off(F, y.*, inc);
            }
        }

        pub fn call(m: BlasLong, n: BlasLong, _: BlasLong, alpha: F, a_in: [*]F, lda: BlasLong, x_in: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, buffer: [*]F) callconv(.c) i32 {
            if (m < 1 or n < 1) return 0;
            var a = a_in;
            var x = x_in;
            const n1 = n >> 3;
            const n2 = n & 7;
            const m3 = m & 3;
            var m1 = m - m3;
            const m2 = (m & (nb_max - 1)) - m3;
            var ybuffer: [8]F = undefined;

            var nb = nb_max;
            while (nb == nb_max) {
                m1 -= nb;
                if (m1 < 0) {
                    if (m2 == 0) break;
                    nb = m2;
                }
                var y_ptr = y;
                var a_ptr = a;
                var xbuffer = x;
                if (inc_x != 1) {
                    xbuffer = buffer;
                    util.gather(F, @intCast(nb), x, inc_x, xbuffer);
                }
                var i: BlasLong = 0;
                while (i < n1) : (i += 1) {
                    if (inc_y == 1) {
                        B.k4x8(nb, lda, a_ptr, xbuffer, y_ptr, alpha);
                        y_ptr += 8;
                    } else {
                        ybuffer = @splat(0);
                        B.k4x8(nb, lda, a_ptr, xbuffer, &ybuffer, alpha);
                        add(8, &ybuffer, &y_ptr, inc_y);
                    }
                    a_ptr += @intCast(lda << 3);
                }
                if (n2 & 4 != 0) {
                    ybuffer[0..4].* = @splat(0);
                    B.k4x4(nb, lda, a_ptr, xbuffer, &ybuffer, alpha);
                    a_ptr += @intCast(lda << 2);
                    add(4, &ybuffer, &y_ptr, inc_y);
                }
                if (n2 & 2 != 0) {
                    B.k4x2(nb, lda, a_ptr, xbuffer, y_ptr, alpha, inc_y);
                    a_ptr += @intCast(lda << 1);
                    y_ptr = off(F, y_ptr, 2 * inc_y);
                }
                if (n2 & 1 != 0) B.k4x1(nb, a_ptr, xbuffer, y_ptr, alpha);
                a += @intCast(nb);
                x = off(F, x, nb * inc_x);
            }
            if (m3 > 0) real.lastRowsT(F, fuse, m3, n, alpha, a, lda, x, inc_x, y, inc_y);
            return 0;
        }
    };
}

/// `sgemv_t`'s kernel, or `dgemv_t`'s.
pub fn Kernel(comptime F: type, comptime power10: bool) driver.Kernel(if (F == f32) .sgemv_t else .dgemv_t) {
    const B = if (F == f32) Single(fma.fuse) else Double(fma.fuse, power10);
    return &GemvT(F, B, fma.fuse).call;
}
