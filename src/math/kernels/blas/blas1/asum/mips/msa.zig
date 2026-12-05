//! MIPS `asum` on the SIMD architecture: OpenBLAS `kernel/mips/{s,d,c,z}asum_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for the cores whose `KERNEL` file names them.
//!
//! Each vector of `|x|` (`AND_VEC_W`, `AND_VEC_D`: the sign bit cleared) goes
//! into one of four sums: vector `j` into sum `j % 4` while whole fours last,
//! then a pair into sums 0 and 1 and a last one into sum 0, as the files'
//! blocks of 16, 8, 4, 2 and 1 do; the sums add as `s0 + ((s1 + s2) + s3)`.
//! The lanes and the scalar tail then add as each file does (`k` below).
//! The vectors' `|x|` is `util.abs`: LLVM takes MSA's `fmax_a`, which keeps
//! the sign, for `@abs` and for the mask alike (issue #197).
//!
//! Upstream's strided `dasum` and `casum` and both `zasum` paths skip their
//! only block at `n == 16` (`if (n > 16)`) and return 0; here it runs. Their
//! strided vectors hold one element or one complex number, and load a whole
//! register from it, past the last element; here only the element is read.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");

const BlasLong = types.BlasLong;

/// Vector `j` of `x`: `lanes` floats, elements of `w` floats `j*lanes/w`
/// onward at stride `inc` (a gather where `inc` is not 1).
fn Src(comptime F: type, comptime lanes: usize, comptime w: usize) type {
    const V = @Vector(lanes, F);
    return struct {
        x: [*]F,
        inc: BlasLong,

        inline fn at(s: @This(), j: usize) V {
            if (s.inc == 1) return util.load(V, s.x + j * lanes);
            var v: V = undefined;
            inline for (0..lanes) |k| {
                const e: BlasLong = @intCast(j * (lanes / w) + k / w);
                v[k] = util.at(F, s.x, e * s.inc * w + k % w).*;
            }
            return v;
        }
    };
}

/// The four sums of `|v|` over `nv` vectors of `src`, added.
inline fn fold(comptime F: type, comptime lanes: usize, comptime w: usize, nv: usize, src: Src(F, lanes, w)) @Vector(lanes, F) {
    const V = @Vector(lanes, F);
    var a: [4]V = @splat(@splat(0));
    const whole = nv - nv % 4;
    var j: usize = 0;
    while (j < whole) : (j += 4) {
        inline for (0..4) |q| a[q] += util.abs(src.at(j + q));
    }
    if (nv & 2 != 0) {
        a[0] += util.abs(src.at(j));
        a[1] += util.abs(src.at(j + 1));
        j += 2;
    }
    if (nv & 1 != 0) a[0] += util.abs(src.at(j));
    return a[0] + ((a[1] + a[2]) + a[3]);
}

/// `sasum_msa.c`, both paths: vectors of four, the last `n % 4` in order
/// into a scalar sum, then the lanes one by one.
fn sasum(n: BlasLong, x: [*]f32, inc_x: BlasLong) callconv(types.kernelCc(f32)) f32 {
    if (n <= 0 or inc_x <= 0) return 0;
    const len: usize = @intCast(n);
    const v = fold(f32, 4, 1, len / 4, .{ .x = x, .inc = inc_x });
    var s: f32 = 0;
    for (len - len % 4..len) |i| s += @abs(util.at(f32, x, @as(BlasLong, @intCast(i)) * inc_x).*);
    inline for (0..4) |k| s += v[k];
    return s;
}

/// `dasum_msa.c`: unit, vectors of two, the last odd element first in the
/// sum, then `l0 + l1`; strided, one element a vector, lane 0 the sum.
fn dasum(n: BlasLong, x: [*]f64, inc_x: BlasLong) callconv(types.kernelCc(f64)) f64 {
    if (n <= 0 or inc_x <= 0) return 0;
    const len: usize = @intCast(n);
    if (inc_x == 1) {
        const v = fold(f64, 2, 1, len / 2, .{ .x = x, .inc = 1 });
        var s: f64 = 0;
        if (len & 1 != 0) s += @abs(x[len - 1]);
        return s + (v[0] + v[1]);
    }
    return fold(f64, 1, 1, len, .{ .x = x, .inc = inc_x })[0];
}

/// `casum_msa.c`: unit, `sasum`'s over `2n` floats; strided, one complex
/// number a vector, then `re + im`.
fn casum(n: BlasLong, x: [*]f32, inc_x: BlasLong) callconv(types.kernelCc(f32)) f32 {
    if (n <= 0 or inc_x <= 0) return 0;
    if (inc_x == 1) return sasum(2 * n, x, 1);
    const v = fold(f32, 2, 2, @intCast(n), .{ .x = x, .inc = inc_x });
    return v[0] + v[1];
}

/// `zasum_msa.c`: one complex number a vector, then `re + im`.
fn zasum(n: BlasLong, x: [*]f64, inc_x: BlasLong) callconv(types.kernelCc(f64)) f64 {
    if (n <= 0 or inc_x <= 0) return 0;
    const v = fold(f64, 2, 2, @intCast(n), .{ .x = x, .inc = inc_x });
    return v[0] + v[1];
}

/// The kernels by slot (`registry.Port`).
pub fn entry(comptime slot: util.Slot) util.SlotFn(slot) {
    return switch (slot) {
        .sasum_k => &sasum,
        .dasum_k => &dasum,
        .casum_k => &casum,
        .zasum_k => &zasum,
        else => @compileError(@tagName(slot) ++ " is not an MSA asum slot"),
    };
}
