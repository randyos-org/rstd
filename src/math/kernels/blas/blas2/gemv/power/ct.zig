//! POWER8 to 10's complex `gemv_t` kernels: `kernel/power/cgemv_t.c` and
//! `zgemv_t_4.c` (`v0.3.34-794-gdbf2c24c9`), whose drivers are
//! `{c,z}gemv_t_4.c`'s, so `../driver_complex.zig`'s `ZgemvT` runs them
//! around the blocks here. Each column's `x*a` and swapped `x*a` sums, their
//! lanes combined by `CONJ` and `XCONJ`, then `alpha` into `y` as the C.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const complex = @import("../driver_complex.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;
const Cform = complex.Cform;

/// `v` with each complex's parts swapped (`swap_mask`, `vec_xxpermdi`).
inline fn swap(comptime V: type, v: V) V {
    return switch (@typeInfo(V).vector.len) {
        2 => @shuffle(@typeInfo(V).vector.child, v, undefined, [2]i32{ 1, 0 }),
        4 => @shuffle(@typeInfo(V).vector.child, v, undefined, [4]i32{ 1, 0, 3, 2 }),
        else => @compileError("two or four lanes"),
    };
}

/// `cgemv_t.c`'s AltiVec blocks, contracted by the core's flags: two
/// vectors of `x*a` a step into each sum, its lanes then added in order.
pub fn Single(comptime f: Cform, comptime fuse: bool) type {
    const V = @Vector(4, f32);
    const same = f.conj == f.xconj;
    return struct {
        fn block(comptime k: usize, n: BlasLong, ap: [k][*]const f32, x: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            var p: [k]V = @splat(@splat(0));
            var r: [k]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 8) {
                const x0 = util.load(V, x + i);
                const x1 = util.load(V, x + i + 4);
                const xr0 = swap(V, x0);
                const xr1 = swap(V, x1);
                inline for (0..k) |c| {
                    const a0 = util.load(V, ap[c] + i);
                    const a1 = util.load(V, ap[c] + i + 4);
                    p[c] += fma.madd(fuse, V, x0, a0, x1 * a1);
                    r[c] += fma.madd(fuse, V, xr0, a0, xr1 * a1);
                }
            }
            inline for (0..k) |c| {
                const v = p[c];
                const w = r[c];
                const tr = if (same) v[0] - v[1] + v[2] - v[3] else v[0] + v[1] + v[2] + v[3];
                const ti = if (same) w[0] + w[1] + w[2] + w[3] else w[0] - w[1] + w[2] - w[3];
                complex.cupdate(f32, fuse, f.xconj, y + 2 * c, alpha[0], alpha[1], tr, ti);
            }
        }

        pub fn k4x4(n: BlasLong, ap: [*]const [*]f32, x: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            block(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, x, y, alpha);
        }

        pub fn k4x2(n: BlasLong, ap: [*]const [*]f32, x: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            block(2, n, .{ ap[0], ap[1] }, x, y, alpha);
        }

        pub fn k4x1(n: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            block(1, n, .{ap}, x, y, alpha);
        }
    };
}

/// `zgemv_t_4.c`'s AltiVec blocks, contracted by the core's flags: `x*a`
/// fused into each sum in turn; POWER10's `4x4` is MMA, its even and odd
/// rows summed apart (`xvf64gerpp`).
pub fn Double(comptime f: Cform, comptime fuse: bool, comptime power10: bool) type {
    const V = @Vector(2, f64);
    const same = f.conj == f.xconj;
    return struct {
        /// The real part and the imaginary of a column's sum, as `CONJ` and
        /// `XCONJ` combine its lanes `p` (`x*a`) and `r` (swapped `x*a`).
        inline fn combine(p: V, r: V) [2]f64 {
            return if (same) .{ p[0] - p[1], r[0] + r[1] } else .{ p[0] + p[1], r[0] - r[1] };
        }

        fn block(comptime k: usize, n: BlasLong, ap: [k][*]const f64, x: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            var p: [k]V = @splat(@splat(0));
            var r: [k]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 2) {
                const vx = util.load(V, x + i);
                const vxr = swap(V, vx);
                inline for (0..k) |c| {
                    const a = util.load(V, ap[c] + i);
                    p[c] = fma.madd(fuse, V, vx, a, p[c]);
                    r[c] = fma.madd(fuse, V, vxr, a, r[c]);
                }
            }
            inline for (0..k) |c| {
                const t = combine(p[c], r[c]);
                complex.cupdate(f64, fuse, f.xconj, y + 2 * c, alpha[0], alpha[1], t[0], t[1]);
            }
        }

        /// POWER10's: per column, `a_r*x` and `a_i*x` summed over the even
        /// rows and the odd apart, from zero, each fused; the two halves
        /// then combined in turn.
        fn mma(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            const z: [2]V = @splat(@splat(0));
            var e: [4][2]V = @splat(z);
            var o: [4][2]V = @splat(z);
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 4) {
                const x0 = util.load(V, x + i);
                const x1 = util.load(V, x + i + 2);
                inline for (0..4) |c| {
                    const a = ap[c] + i;
                    e[c][0] = @mulAdd(V, @splat(a[0]), x0, e[c][0]);
                    e[c][1] = @mulAdd(V, @splat(a[1]), x0, e[c][1]);
                    o[c][0] = @mulAdd(V, @splat(a[2]), x1, o[c][0]);
                    o[c][1] = @mulAdd(V, @splat(a[3]), x1, o[c][1]);
                }
            }
            inline for (0..4) |c| {
                const er = e[c][0];
                const ei = e[c][1];
                const odr = o[c][0];
                const odi = o[c][1];
                var tr: f64 = undefined;
                var ti: f64 = undefined;
                if (same) {
                    tr = er[0] - ei[1];
                    ti = er[1] + ei[0];
                    tr += odr[0] - odi[1];
                    ti += odr[1] + odi[0];
                } else {
                    tr = er[0] + ei[1];
                    ti = er[1] - ei[0];
                    tr += odr[0] + odi[1];
                    ti += odr[1] - odi[0];
                }
                complex.cupdate(f64, fuse, f.xconj, y + 2 * c, alpha[0], alpha[1], tr, ti);
            }
        }

        pub fn k4x4(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            if (power10) return mma(n, ap, x, y, alpha);
            block(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, x, y, alpha);
        }

        pub fn k4x2(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            block(2, n, .{ ap[0], ap[1] }, x, y, alpha);
        }

        pub fn k4x1(n: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            block(1, n, .{ap}, x, y, alpha);
        }
    };
}

/// The complex `gemv_t` kernel `slot`, its `zgemv` `4x4` MMA on POWER10.
pub fn Kernel(comptime slot: Slot, comptime power10: bool) util.SlotFn(slot) {
    const f = comptime complex.cform(slot);
    if (@tagName(slot)[0] == 'c') return &complex.ZgemvT(slot, .{ .nbmax = 1024 }, Single(f, fma.fuse), fma.fuse).call;
    return &complex.ZgemvT(slot, .{ .nbmax = 4096 }, Double(f, fma.fuse, power10), fma.fuse).call;
}
