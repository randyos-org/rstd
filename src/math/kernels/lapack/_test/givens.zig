//! `../gghrd.zig`'s `givens` near both ends of the range (#960): finite,
//! unitary, and zeroing `g`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const gghrd_reduce = @import("../gghrd.zig");

const testing = std.testing;
const Float = types.Float;

fn rotation(comptime T: type, f: T, g: T) !void {
    const F = Float(T);
    const r = gghrd_reduce.givens(T, f, g);
    try testing.expect(std.math.isFinite(r.c) and ops.isFinite(T, r.s) and ops.isFinite(T, r.r));
    const eps = std.math.floatEps(F);
    try testing.expect(@abs(r.c * r.c + ops.abs2(T, r.s) - 1) <= 8 * eps);
    // `[c s; -conj(s) c] (f, g) = (r, 0)`, relative to `|(f, g)|`
    const scale = @max(ops.abs(T, f), ops.abs(T, g));
    const fs = ops.divReal(T, f, scale);
    const gs = ops.divReal(T, g, scale);
    var xs = fs;
    var ys = gs;
    gghrd_reduce.rotPair(T, r.c, r.s, &xs, &ys);
    try testing.expect(ops.abs(T, ys) <= 8 * eps);
    // `|r|` the pair's norm, to the last bit a subnormal `r` keeps
    const h = std.math.hypot(ops.abs(T, fs), ops.abs(T, gs));
    try testing.expect(@abs(ops.abs(T, ops.divReal(T, r.r, scale)) - h) <= 8 * eps * h + 4 * std.math.floatTrueMin(F) / scale);
}

test "givens: pairs of tiny and huge norms stay finite and zero g" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| {
        const F = Float(T);
        const tiny = std.math.floatMin(F);
        const huge = std.math.floatMax(F);
        // subnormal, near the overflow of `1 / hypot`, normal, and past `hypot`'s range
        for ([_][2]F{ .{ tiny / 1024, tiny / 4096 }, .{ tiny / 8, tiny / 2 }, .{ 1.6e-33, 3e-36 }, .{ 0.75, -2.5 }, .{ huge / 2, huge / 3 }, .{ -huge / 4, huge / 1.5 } }) |p| {
            try rotation(T, ops.scalar(T, p[0]), ops.scalar(T, p[1]));
            if (comptime types.isComplex(T)) try rotation(T, .{ .re = p[0], .im = p[1] }, .{ .re = p[1], .im = -p[0] });
        }
    }
}
