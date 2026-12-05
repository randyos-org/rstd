//! POWER8 to 10's complex `gemv_n` kernels: `kernel/power/cgemv_n.c`,
//! `zgemv_n_4.c` and `zgemv_n_power10.c` (`v0.3.34-794-gdbf2c24c9`), whose
//! drivers are `{c,z}gemv_n_4.c`'s, so `../driver_complex.zig`'s `ZgemvN`
//! runs them around the blocks here. `CONJ` and `XCONJ` sign `x` (`vx_r`,
//! `vx_i`) as the C does; `alpha` applies in `add_y`.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const driver = @import("../driver.zig");
const complex = @import("../driver_complex.zig");
const real = @import("../driver_real.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;
const Cform = complex.Cform;
const off = driver.off;

/// `v` with each complex's parts swapped (`swap_mask`, `vec_xxpermdi`).
inline fn swap(comptime V: type, v: V) V {
    return switch (@typeInfo(V).vector.len) {
        2 => @shuffle(@typeInfo(V).vector.child, v, undefined, [2]i32{ 1, 0 }),
        4 => @shuffle(@typeInfo(V).vector.child, v, undefined, [4]i32{ 1, 0, 3, 2 }),
        else => @compileError("two or four lanes"),
    };
}

/// `vx_r` and `vx_i` of `(xr, xi)`: `{xr, xr}` and `{-xi, xi}` where `CONJ`
/// and `XCONJ` agree, else `{xr, -xr}` and `{xi, xi}`, repeated.
inline fn signed(comptime V: type, comptime same: bool, xr: @typeInfo(V).vector.child, xi: @typeInfo(V).vector.child) [2]V {
    var r: V = undefined;
    var i: V = undefined;
    inline for (0..@typeInfo(V).vector.len / 2) |j| {
        r[2 * j] = xr;
        r[2 * j + 1] = if (same) xr else -xr;
        i[2 * j] = if (same) -xi else xi;
        i[2 * j + 1] = xi;
    }
    return .{ r, i };
}

/// `cgemv_n.c`'s AltiVec blocks, contracted by the core's flags: each
/// statement's products a chain added to `y`.
pub fn Single(comptime f: Cform, comptime fuse: bool) type {
    const V = @Vector(4, f32);
    const same = f.conj == f.xconj;
    return struct {
        /// `y += a0*vx0_r + ...`, then `y += swap(a0)*vx0_i + ...`.
        pub fn k4x4(n: BlasLong, ap: [*]const [*]f32, x: [*]f32, y: [*]f32) void {
            var vr: [4]V = undefined;
            var vi: [4]V = undefined;
            inline for (0..4) |c| {
                vr[c], vi[c] = signed(V, same, x[2 * c], x[2 * c + 1]);
            }
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 4) {
                var a: [4]V = undefined;
                var s: [4]V = undefined;
                inline for (0..4) |c| a[c] = util.load(V, ap[c] + i);
                inline for (0..4) |c| s[c] = swap(V, a[c]);
                var v = util.load(V, y + i) + real.chain(V, fuse, a, vr);
                v += real.chain(V, fuse, s, vi);
                util.store(V, y + i, v);
            }
        }

        /// `y += a0*vx0_r + a1*vx1_r + swap(a0)*vx0_i + swap(a1)*vx1_i`.
        pub fn k4x2(n: BlasLong, ap: [*]const [*]f32, x: [*]f32, y: [*]f32) void {
            const x0 = signed(V, same, x[0], x[1]);
            const x1 = signed(V, same, x[2], x[3]);
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 4) {
                const a0 = util.load(V, ap[0] + i);
                const a1 = util.load(V, ap[1] + i);
                const s = real.chain(V, fuse, [4]V{ a0, a1, swap(V, a0), swap(V, a1) }, [4]V{ x0[0], x1[0], x0[1], x1[1] });
                util.store(V, y + i, util.load(V, y + i) + s);
            }
        }

        /// `y += a0*vx0_r + swap(a0)*vx0_i`.
        pub fn k4x1(n: BlasLong, ap: [*]f32, x: [*]f32, y: [*]f32) void {
            const x0 = signed(V, same, x[0], x[1]);
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 4) {
                const a0 = util.load(V, ap + i);
                const s = fma.madd(fuse, V, a0, x0[0], swap(V, a0) * x0[1]);
                util.store(V, y + i, util.load(V, y + i) + s);
            }
        }
    };
}

/// `zgemv_n_4.c`'s AltiVec blocks (and `zgemv_n_power10.c`'s, the same but
/// for its MMA `4x8`), contracted by the core's flags: each product fused
/// into `y` in turn.
pub fn Double(comptime f: Cform, comptime fuse: bool) type {
    const V = @Vector(2, f64);
    const same = f.conj == f.xconj;
    return struct {
        /// `y` plus each column times `vx_r`, then each swapped times `vx_i`.
        inline fn columns(comptime k: usize, n: BlasLong, c: [k][*]const f64, x: [*]f64, y: [*]f64) void {
            var vr: [k]V = undefined;
            var vi: [k]V = undefined;
            inline for (0..k) |j| {
                vr[j], vi[j] = signed(V, same, x[2 * j], x[2 * j + 1]);
            }
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 2) {
                var v = util.load(V, y + i);
                inline for (0..k) |j| v = fma.madd(fuse, V, util.load(V, c[j] + i), vr[j], v);
                inline for (0..k) |j| v = fma.madd(fuse, V, swap(V, util.load(V, c[j] + i)), vi[j], v);
                util.store(V, y + i, v);
            }
        }

        pub fn k4x4(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64) void {
            columns(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, x, y);
        }

        pub fn k4x2(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64) void {
            columns(2, n, .{ ap[0], ap[1] }, x, y);
        }

        /// `y += a0*vx0_r + swap(a0)*vx0_i`.
        pub fn k4x1(n: BlasLong, ap: [*]f64, x: [*]f64, y: [*]f64) void {
            const x0 = signed(V, same, x[0], x[1]);
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 2) {
                const a0 = util.load(V, ap + i);
                const s = fma.madd(fuse, V, a0, x0[0], swap(V, a0) * x0[1]);
                util.store(V, y + i, util.load(V, y + i) + s);
            }
        }

        /// POWER10's MMA `4x8`: per row, `a_r` and `a_i` times `x` summed
        /// over the columns (`xvf64ger`, then fused), then combined and
        /// added to `y` (`SAVE_RESULT`).
        pub fn k4x8(n: BlasLong, ap: [*]const [*]f64, x: [*]f64, y: [*]f64) void {
            var vx: [8]V = undefined;
            inline for (0..8) |c| vx[c] = .{ x[2 * c], x[2 * c + 1] };
            var i: usize = 0;
            while (i < 2 * @as(usize, @intCast(n))) : (i += 2) {
                var sr: V = @as(V, @splat(ap[0][i])) * vx[0];
                var si: V = @as(V, @splat(ap[0][i + 1])) * vx[0];
                inline for (1..8) |c| {
                    sr = @mulAdd(V, @splat(ap[c][i]), vx[c], sr);
                    si = @mulAdd(V, @splat(ap[c][i + 1]), vx[c], si);
                }
                const t: V = if (same) .{ sr[0] - si[1], sr[1] + si[0] } else .{ sr[0] + si[1], sr[1] - si[0] };
                util.store(V, y + i, util.load(V, y + i) + t);
            }
        }

        /// `y += alpha*src` at any stride: `src*valpha_r`, then swapped
        /// `src*valpha_i`, each fused into `y`.
        pub fn add_y(count: BlasLong, src: [*]f64, dest: [*]f64, inc_dest: BlasLong, ar: f64, ai: f64) void {
            const va_r: V = if (f.xconj) .{ ar, -ar } else .{ ar, ar };
            const va_i: V = if (f.xconj) .{ ai, ai } else .{ -ai, ai };
            for (0..@intCast(count)) |k| {
                const d = off(f64, dest, @as(BlasLong, @intCast(k)) * inc_dest);
                const s = util.load(V, src + 2 * k);
                var v = fma.madd(fuse, V, s, va_r, util.load(V, d));
                v = fma.madd(fuse, V, swap(V, s), va_i, v);
                util.store(V, d, v);
            }
        }
    };
}

/// The complex `gemv_n` kernel `slot`, eight columns a step in `zgemv` on
/// POWER10.
pub fn Kernel(comptime slot: Slot, comptime power10: bool) util.SlotFn(slot) {
    const f = comptime complex.cform(slot);
    if (@tagName(slot)[0] == 'c') return &complex.ZgemvN(slot, .{ .nbmax = 1024 }, Single(f, fma.fuse), fma.fuse).call;
    return &complex.ZgemvN(slot, .{ .nbmax = 4096, .wide = power10 }, Double(f, fma.fuse), fma.fuse).call;
}
