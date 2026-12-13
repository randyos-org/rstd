//! MIPS `dot` on the SIMD architecture: OpenBLAS `kernel/mips/{d,c,z}dot_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for the cores whose `KERNEL` file names them.
//!
//! The C is GCC vector arithmetic: `acc += a * b` and `acc -= a * b` on
//! whole MSA registers, contracted by the core's flags (`fma.madd`, `fuse`).
//! The complex files split pairs into real and imaginary vectors (`pckev`,
//! `pckod`), a group of `16 / @sizeOf(F)` complex numbers each, and keep
//! four pairs of sums, group `q` of a block into pair `q`; the pairs add as
//! `p0 + ((p1 + p2) + p3)`. Each sum takes its two products in upstream's
//! order: `re += xr*yr` then `re -= xi*yi`; `im += xi*yr` then `im += xr*yi`
//! (signs flipped for `*dotc`).

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const CComplex = types.CComplex;
const Slot = util.Slot;

/// `ddot_msa.c`: unit, vector `j` into sum `j % 4` over whole fours, then a
/// pair into sums 0 and 1 and a last one into 0; the odd element into the
/// scalar sum first, then `s0 + ((s1 + s2) + s3)` lane by lane. Strided,
/// one scalar sum in order.
pub fn Ddot(comptime fuse: bool) type {
    const V = @Vector(2, f64);
    return struct {
        pub fn k(n: BlasLong, x: [*]f64, inc_x: BlasLong, y: [*]f64, inc_y: BlasLong) callconv(.c) f64 {
            var dot: f64 = 0;
            if (n < 1) return dot;
            const len: usize = @intCast(n);
            if (inc_x != 1 or inc_y != 1) {
                var i: BlasLong = 0;
                while (i < n) : (i += 1) dot = fma.madd(fuse, f64, util.at(f64, y, i * inc_y).*, util.at(f64, x, i * inc_x).*, dot);
                return dot;
            }
            var a: [4]V = @splat(@splat(0));
            const nv = len / 2;
            const whole = nv - nv % 4;
            var j: usize = 0;
            while (j < whole) : (j += 4) {
                inline for (0..4) |q| a[q] = fma.madd(fuse, V, util.load(V, y + 2 * (j + q)), util.load(V, x + 2 * (j + q)), a[q]);
            }
            if (nv & 2 != 0) {
                inline for (0..2) |q| a[q] = fma.madd(fuse, V, util.load(V, y + 2 * (j + q)), util.load(V, x + 2 * (j + q)), a[q]);
                j += 2;
            }
            if (nv & 1 != 0) a[0] = fma.madd(fuse, V, util.load(V, y + 2 * j), util.load(V, x + 2 * j), a[0]);
            if (len & 1 != 0) dot = fma.madd(fuse, f64, y[len - 1], x[len - 1], dot);
            const s = a[0] + ((a[1] + a[2]) + a[3]);
            dot += s[0];
            dot += s[1];
            return dot;
        }
    };
}

/// The complex kernels: `F` is `f32` (`cdot_msa.c`) or `f64` (`zdot_msa.c`),
/// `conj` the `*dotc` form (`CONJ`).
pub fn Cdot(comptime F: type, comptime conj: bool, comptime fuse: bool) type {
    // complex numbers a group, and a vector, holds
    const g = 16 / @sizeOf(F);
    const V = @Vector(g, F);
    // `OP1`, `OP2`: the signs of `xi*yi` into `re` and of `xi*yr` into `im`
    const op1: F = if (conj) 1 else -1;
    const op2: F = if (conj) -1 else 1;
    return struct {
        /// A pair of sums takes group `xr`, `xi`, `yr`, `yi`.
        inline fn group(re: *V, im: *V, xr: V, xi: V, yr: V, yi: V) void {
            re.* = fma.madd(fuse, V, xr, yr, re.*);
            re.* = fma.madd(fuse, V, xi * @as(V, @splat(op1)), yi, re.*);
            im.* = fma.madd(fuse, V, xi * @as(V, @splat(op2)), yr, im.*);
            im.* = fma.madd(fuse, V, xr, yi, im.*);
        }

        /// Group `q` of complex numbers `q*g ..` at stride `inc` (in
        /// complex numbers), split into parts; `padded`, zeros past `n`
        /// (`zdot`'s last odd number, packed with a zero vector).
        inline fn parts(comptime padded: bool, p: [*]F, inc: BlasLong, q: usize, n: usize) [2]V {
            var r: V = @splat(0);
            var i: V = @splat(0);
            inline for (0..g) |l| {
                const e = q * g + l;
                if (!padded or e < n) {
                    const at = @as(BlasLong, @intCast(e)) * inc * 2;
                    r[l] = util.at(F, p, at).*;
                    i[l] = util.at(F, p, at + 1).*;
                }
            }
            return .{ r, i };
        }

        inline fn addGroup(comptime padded: bool, re: *V, im: *V, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, q: usize, n: usize) void {
            const xv = parts(padded, x, inc_x, q, n);
            const yv = parts(padded, y, inc_y, q, n);
            group(re, im, xv[0], xv[1], yv[0], yv[1]);
        }

        /// The scalar step of `cdot`'s tail and strided loop.
        inline fn scalar(dot: *[2]F, x0: F, x1: F, y0: F, y1: F) void {
            // `x0*y0 OP3 x1*y1` and `x1*y0 OP4 x0*y1`: the first product fused
            dot[0] += fma.madd(fuse, F, x0, y0, op1 * (x1 * y1));
            dot[1] += op2 * fma.madd(fuse, F, x1, y0, op2 * (x0 * y1));
        }

        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong) callconv(.c) CComplex(F) {
            var dot: [2]F = .{ 0, 0 };
            if (n < 1) return .{ .re = 0, .im = 0 };
            const len: usize = @intCast(n);
            const unit = inc_x == 1 and inc_y == 1;
            if (F == f32 and !unit) {
                var i: BlasLong = 0;
                while (i < n) : (i += 1) scalar(&dot, util.at(F, x, 2 * i * inc_x).*, util.at(F, x, 2 * i * inc_x + 1).*, util.at(F, y, 2 * i * inc_y).*, util.at(F, y, 2 * i * inc_y + 1).*);
                return .{ .re = dot[0], .im = dot[1] };
            }
            var re: [4]V = @splat(@splat(0));
            var im: [4]V = @splat(@splat(0));
            // blocks of four groups, then two, one, and for `zdot` a half
            const per = 4 * g;
            var q: usize = 0;
            for (0..len / per) |_| {
                inline for (0..4) |p| addGroup(false, &re[p], &im[p], x, inc_x, y, inc_y, q + p, len);
                q += 4;
            }
            if (len & (2 * g) != 0) {
                inline for (0..2) |p| addGroup(false, &re[p], &im[p], x, inc_x, y, inc_y, q + p, len);
                q += 2;
            }
            if (len & g != 0) {
                addGroup(false, &re[0], &im[0], x, inc_x, y, inc_y, q, len);
                q += 1;
            }
            if (F == f64) {
                if (len & 1 != 0) addGroup(true, &re[0], &im[0], x, inc_x, y, inc_y, q, len);
            } else {
                var i = q * g;
                while (i < len) : (i += 1) scalar(&dot, x[2 * i], x[2 * i + 1], y[2 * i], y[2 * i + 1]);
            }
            const r = re[0] + ((re[1] + re[2]) + re[3]);
            const m = im[0] + ((im[1] + im[2]) + im[3]);
            if (g == 2) {
                dot[0] += r[0] + r[1];
                dot[1] += m[0] + m[1];
            } else {
                dot[0] += ((r[0] + r[1]) + r[2]) + r[3];
                dot[1] += ((m[0] + m[1]) + m[2]) + m[3];
            }
            return .{ .re = dot[0], .im = dot[1] };
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy.
pub fn entry(comptime slot: Slot) kernel.Kernel(slot) {
    return With(fma.fuse).entry(slot);
}

/// The same under policy `fuse`, for the tests.
pub fn With(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) kernel.Kernel(slot) {
            return switch (slot) {
                .ddot_k => &Ddot(fuse).k,
                .cdotu_k => &Cdot(f32, false, fuse).k,
                .cdotc_k => &Cdot(f32, true, fuse).k,
                .zdotu_k => &Cdot(f64, false, fuse).k,
                .zdotc_k => &Cdot(f64, true, fuse).k,
                else => @compileError(@tagName(slot) ++ " is not an MSA dot slot"),
            };
        }
    };
}
