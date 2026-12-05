//! zarch's complex `gemv`: OpenBLAS `kernel/zarch/{c,z}gemv_{n,t}_4.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Z13 (`zgemv`) and Z14 (both), all eight
//! forms. The drivers are x86_64's `{c,z}gemv_{n,t}_4.c`
//! (`../driver_complex.zig`), `NBMAX` 2048 for `cgemv`, 1024 for `zgemv`; the
//! blocks are vector asm, fused by name.
//!
//! `x` signed by `CONJ` and `XCONJ`: `xs` is `(-xi, xr)` where they agree,
//! else `(xi, -xr)`. `n`: per row, each column's `ar*x`, then `ai*xs`, fused
//! into `y` in turn. `t`: per column, the sums of `ar*x` and of `ai*xs` apart
//! (`cgemv`'s even and odd rows apart too), then added. `alpha` comes last,
//! `t*(ar, ar)` then `swapped(t)*(-ai, ai)` fused into `y`, or with `XCONJ`
//! `(ar, -ar)` and `(ai, ai)`; `n`'s `add_y_4` so at a unit stride.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const complex = @import("../driver_complex.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;
const Cform = complex.Cform;

/// Lane shuffles over `w` floats, a complex number per pair.
fn Lanes(comptime F: type, comptime w: usize) type {
    const V = @Vector(w, F);
    return struct {
        fn mask(comptime a: i32, comptime b: i32) @Vector(w, i32) {
            var m: @Vector(w, i32) = undefined;
            for (0..w / 2) |j| {
                m[2 * j] = 2 * @as(i32, @intCast(j)) + a;
                m[2 * j + 1] = 2 * @as(i32, @intCast(j)) + b;
            }
            return m;
        }

        /// Each complex's parts swapped (`vpdi`, `verllg`).
        inline fn swap(v: V) V {
            return @shuffle(F, v, undefined, mask(1, 0));
        }

        /// Each complex's real part in both lanes (`vlrepg`, `vperm`).
        inline fn real(v: V) V {
            return @shuffle(F, v, undefined, mask(0, 0));
        }

        /// Each complex's imaginary part in both lanes.
        inline fn imag(v: V) V {
            return @shuffle(F, v, undefined, mask(1, 1));
        }

        /// `v` with its even lanes negated, or its odd ones (`vflcdb`).
        inline fn negate(comptime even: bool, v: V) V {
            var m: @Vector(w, bool) = undefined;
            inline for (0..w) |l| m[l] = (l % 2 == 0) == even;
            return @select(F, m, -v, v);
        }

        /// `xs` of each complex in `v`.
        inline fn signed(comptime same: bool, v: V) V {
            return negate(same, swap(v));
        }

        /// `t` times `alpha`, fused into `y` as the blocks do.
        inline fn scale(comptime xconj: bool, t: V, y: V, ar: F, ai: F) V {
            const va_r: V = if (xconj) negate(false, @splat(ar)) else @splat(ar);
            const va_i: V = if (xconj) @splat(ai) else negate(true, @splat(ai));
            return @mulAdd(V, swap(t), va_i, @mulAdd(V, t, va_r, y));
        }
    };
}

/// The `n` blocks of form `f` over floats `F`, and `add_y_4`.
pub fn N(comptime F: type, comptime f: Cform) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    const L = Lanes(F, W);
    const same = f.conj == f.xconj;
    return struct {
        /// `y` plus each column `c` times `x`, fused in turn.
        fn columns(comptime k: usize, n: BlasLong, c: [k][*]const F, x: [*]F, y: [*]F) void {
            var xv: [k]V = undefined;
            var xs: [k]V = undefined;
            inline for (0..k) |j| {
                inline for (0..W / 2) |l| {
                    xv[j][2 * l] = x[2 * j];
                    xv[j][2 * l + 1] = x[2 * j + 1];
                }
                xs[j] = L.signed(same, xv[j]);
            }
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += W) {
                var v = util.load(V, y + i);
                inline for (0..k) |j| {
                    const a = util.load(V, c[j] + i);
                    v = @mulAdd(V, L.real(a), xv[j], v);
                    v = @mulAdd(V, L.imag(a), xs[j], v);
                }
                util.store(V, y + i, v);
            }
        }

        pub fn k4x4(n: BlasLong, ap: [*]const [*]F, x: [*]F, y: [*]F) void {
            columns(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, x, y);
        }

        pub fn k4x2(n: BlasLong, ap: [*]const [*]F, x: [*]F, y: [*]F) void {
            columns(2, n, .{ ap[0], ap[1] }, x, y);
        }

        pub fn k4x1(n: BlasLong, ap: [*]F, x: [*]F, y: [*]F) void {
            columns(1, n, .{ap}, x, y);
        }

        /// `add_y_4`: `dest += alpha*src`, fused; a unit stride only.
        pub fn add_y_asm(n: BlasLong, src: [*]F, dest: [*]F, _: BlasLong, ar: F, ai: F) void {
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += W) {
                util.store(V, dest + i, L.scale(f.xconj, util.load(V, src + i), util.load(V, dest + i), ar, ai));
            }
        }
    };
}

/// The `t` blocks of form `f` over floats `F`.
pub fn T(comptime F: type, comptime f: Cform) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    const C = @Vector(2, F);
    const L = Lanes(F, W);
    const same = f.conj == f.xconj;
    return struct {
        /// Columns `c` dotted with `x` over `n` rows, then `alpha` into `y`.
        fn block(comptime k: usize, n: BlasLong, c: [k][*]const F, x: [*]F, y: [*]F, alpha: [*]const F) void {
            var p: [k]V = @splat(@splat(0));
            var q: [k]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += W) {
                const xv = util.load(V, x + i);
                const xs = L.signed(same, xv);
                inline for (0..k) |j| {
                    const a = util.load(V, c[j] + i);
                    p[j] = @mulAdd(V, L.real(a), xv, p[j]);
                    q[j] = @mulAdd(V, L.imag(a), xs, q[j]);
                }
            }
            inline for (0..k) |j| {
                const s = p[j] + q[j];
                // `vrepg`: the odd rows' lanes onto the even ones'
                const t: C = if (W == 2) s else .{ s[0] + s[2], s[1] + s[3] };
                const v: C = .{ y[2 * j], y[2 * j + 1] };
                const r = Lanes(F, 2).scale(f.xconj, t, v, alpha[0], alpha[1]);
                y[2 * j] = r[0];
                y[2 * j + 1] = r[1];
            }
        }

        pub fn k4x4(n: BlasLong, ap: [*]const [*]F, x: [*]F, y: [*]F, alpha: [*]const F) void {
            block(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, x, y, alpha);
        }

        pub fn k4x2(n: BlasLong, ap: [*]const [*]F, x: [*]F, y: [*]F, alpha: [*]const F) void {
            block(2, n, .{ ap[0], ap[1] }, x, y, alpha);
        }

        pub fn k4x1(n: BlasLong, ap: [*]F, x: [*]F, y: [*]F, alpha: [*]const F) void {
            block(1, n, .{ap}, x, y, alpha);
        }
    };
}

/// The kernels by slot, the C contracted by policy `fuse`.
pub fn Kernels(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            const f = comptime complex.cform(slot);
            const F = if (@tagName(slot)[0] == 'c') f32 else f64;
            const nb_max = if (F == f32) 2048 else 1024;
            if (f.trans) return &complex.ZgemvT(slot, .{ .nbmax = nb_max }, T(F, f), fuse).call;
            return &complex.ZgemvN(slot, .{ .nbmax = nb_max }, N(F, f), fuse).call;
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return Kernels(fma.fuse).entry(slot);
}
