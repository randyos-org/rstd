//! The drivers of `kernel/x86_64/srot.c` and `drot.c` (`rot_compute`): unit
//! strides to the block (intrinsics, or the C block on `../simd/intrin.h`),
//! others to the C loop. Intrinsics fuse by name; the C contracts by the
//! core's flags (`fma.madd`), so FMA cores give one value on every path. No
//! BLAS-root imports (`_kernel.zig`).

const std = @import("std");
const sysinfo = @import("builtin");
const util = @import("../../util.zig");
const types = @import("../../types.zig");
const fma = @import("../../fma.zig");
const uk = @import("../../uk_block.zig");
const coretypes = @import("../../cpu/coretypes.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// The kernels an architecture's `<arch>/kernel.zig` iterates over: the real
/// ones driven here, and the complex ones only converted assembly fills.
pub const slots = [_]Slot{ .srot_k, .drot_k, .csrot_k, .zdrot_k };

/// The element type of `slot`, one of the real `slots`.
pub fn Elem(comptime slot: Slot) type {
    return switch (slot) {
        .srot_k => f32,
        .drot_k => f64,
        else => @compileError(@tagName(slot) ++ " is not a real rot kernel"),
    };
}

/// Vtable slot type of `slot`.
pub fn Kernel(comptime slot: Slot) type {
    return util.SlotFn(slot);
}

/// One element: `c*x + s*y` into `x`, `c*y - s*x` into `y`, with the products
/// `s*y` and `s*x` rounded and each fused into the other (`fuse`); `y` is
/// stored first, as the C's loop does.
pub inline fn rotate(comptime F: type, comptime fuse: bool, x: *F, y: *F, c: F, s: F) void {
    const xv = x.*;
    const yv = y.*;
    const temp = fma.madd(fuse, F, c, xv, s * yv);
    y.* = fma.madd(fuse, F, c, yv, -(s * xv));
    x.* = temp;
}

/// `count` vectors of `V` from `i` on, rotated as the intrinsics do:
/// `t = s*y; t = fmadd(c, x, t)` into `x`, `t = s*x; t = fmsub(c, y, t)` into `y`.
pub inline fn rotateVectors(comptime V: type, comptime count: comptime_int, x: [*]@typeInfo(V).vector.child, y: [*]@typeInfo(V).vector.child, i: usize, c: V, s: V) void {
    const l = @typeInfo(V).vector.len;
    var xv: [count]V = undefined;
    var yv: [count]V = undefined;
    inline for (0..count) |k| {
        xv[k] = util.load(V, x + i + k * l);
        yv[k] = util.load(V, y + i + k * l);
    }
    inline for (0..count) |k| util.store(V, x + i + k * l, @mulAdd(V, c, xv[k], s * yv[k]));
    inline for (0..count) |k| util.store(V, y + i + k * l, @mulAdd(V, c, yv[k], -(s * xv[k])));
}

/// `V_SIMD` of `../simd/intrin.h` for the core being built: 512 with
/// AVX-512VL, 256 with AVX2, 128 with SSE2.
const v_simd: comptime_int = if (util.x86Has(.avx512vl)) 512 else if (util.x86Has(.avx2)) 256 else if (util.x86Has(.sse2)) 128 else 0;
const has_fma3 = util.x86Has(.fma);

/// The drivers' own `<p>rot_kernel`, for a core whose chain names no block:
/// vectors of `V_SIMD` bits four at a time, then one, then the C tail; or,
/// where the C takes no vectors, its unrolled scalar loop.
fn Fallback(comptime F: type, comptime fuse: bool) type {
    const vector = if (F == f64) v_simd > 256 else v_simd != 0 and (has_fma3 or v_simd > 128);
    return struct {
        pub fn run(n: BlasLong, x: [*]F, y: [*]F, c: F, s: F) void {
            const len: usize = @intCast(n);
            var i: usize = 0;
            if (comptime vector) {
                const l = v_simd / @bitSizeOf(F);
                const V = @Vector(l, F);
                const cv: V = @splat(c);
                const sv: V = @splat(s);
                const x4 = len & ~@as(usize, 4 * l - 1);
                const x1 = len & ~@as(usize, l - 1);
                while (i < x4) : (i += 4 * l) rotateVectors(V, 4, x, y, i, cv, sv);
                while (i < x1) : (i += l) rotateVectors(V, 1, x, y, i, cv, sv);
            } else {
                const n1 = len & ~@as(usize, 7);
                while (i < n1) : (i += 4) {
                    inline for (0..4) |k| rotate(F, fuse, &x[i + k], &y[i + k], c, s);
                }
            }
            while (i < len) : (i += 1) rotate(F, fuse, &x[i], &y[i], c, s);
        }
    };
}

/// Elements the strided loop takes in one vector: GCC vectorizes
/// `rot_compute`'s loop, and element by element `srot` at stride 2 ran at
/// 0.82 of it on Zen 5, 1.02 with 4 (#1663); `drot` four wide ran at 1.02 to
/// 1.08 of it, two wide at 0.78 to 0.84 (#1742).
const strided_width = 4;

/// Whether `n` elements `inc_x` and `inc_y` apart from `x` and `y` are all
/// distinct, so a block's loads may go before its stores and give the
/// element-by-element loop's values.
fn apart(comptime F: type, n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong) bool {
    if (inc_x == 0 or inc_y == 0) return false;
    const xs = span(F, n, x, inc_x);
    const ys = span(F, n, y, inc_y);
    return xs[1] <= ys[0] or ys[1] <= xs[0];
}

/// The byte range `[lo, hi)` that `n` elements `inc` apart from `p` cover.
fn span(comptime F: type, n: BlasLong, p: [*]F, inc: BlasLong) [2]usize {
    const a = @intFromPtr(p);
    const b = @intFromPtr(util.at(F, p, (n - 1) * inc));
    return .{ @min(a, b), @max(a, b) + @sizeOf(F) };
}

/// The whole `strided_width` blocks of `n` elements rotated as `rotate`
/// does, each loaded first, in vectors as GCC's loop does, then stored `y`
/// first; the count done. Pointers step by byte strides: element offsets
/// cost each block address arithmetic that left Zen 5's loop waiting on its
/// front end (#1742).
fn strided(comptime F: type, comptime fuse: bool, n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) BlasLong {
    const w = strided_width;
    const V = @Vector(w, F);
    const sx: usize = @bitCast(inc_x *% @sizeOf(F));
    const sy: usize = @bitCast(inc_y *% @sizeOf(F));
    var px = @intFromPtr(x);
    var py = @intFromPtr(y);
    const cv: V = @splat(c);
    const sv: V = @splat(s);
    const blocks: usize = @intCast(@divTrunc(n, w));
    for (0..blocks) |_| {
        var xv: V = undefined;
        var yv: V = undefined;
        inline for (0..w) |k| {
            xv[k] = @as(*const F, @ptrFromInt(px +% k *% sx)).*;
            yv[k] = @as(*const F, @ptrFromInt(py +% k *% sy)).*;
        }
        const xo = fma.madd(fuse, V, cv, xv, sv * yv);
        const yo = fma.madd(fuse, V, cv, yv, -(sv * xv));
        inline for (0..w) |k| @as(*F, @ptrFromInt(py +% k *% sy)).* = yo[k];
        inline for (0..w) |k| @as(*F, @ptrFromInt(px +% k *% sx)).* = xo[k];
        px +%= w *% sx;
        py +%= w *% sy;
    }
    return @intCast(blocks * w);
}

/// `CNAME` (`rot_compute` on one thread) of `slot` around `B`.
fn Driver(comptime slot: Slot, comptime B: type, comptime fuse: bool) type {
    const F = Elem(slot);
    return struct {
        pub fn call(n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) callconv(.c) i32 {
            if (n <= 0) return 0;
            if (inc_x == 1 and inc_y == 1) {
                B.run(n, x, y, c, s);
                return 0;
            }
            var i: BlasLong = 0;
            if (apart(F, n, x, inc_x, y, inc_y)) i = strided(F, fuse, n, x, inc_x, y, inc_y, c, s);
            var ix = i * inc_x;
            var iy = i * inc_y;
            while (i < n) : (i += 1) {
                rotate(F, fuse, util.at(F, x, ix), util.at(F, y, iy), c, s);
                ix += inc_x;
                iy += inc_y;
            }
            return 0;
        }
    };
}

/// The kernel `slot` of the core whose index entry is `e` (`uk_block.driven`).
pub fn entryOf(comptime slot: Slot, comptime core: coretypes.X86CoreType, comptime e: uk.Entry, comptime Vector: fn (comptime Slot) type) Kernel(slot) {
    _ = core;
    const B = switch (e.block) {
        .vector => Vector(slot),
        .none => Fallback(Elem(slot), fma.fuse),
        .assembly => @compileError("no rot microkernel is assembly"),
    };
    return &Driver(slot, B, fma.fuse).call;
}
