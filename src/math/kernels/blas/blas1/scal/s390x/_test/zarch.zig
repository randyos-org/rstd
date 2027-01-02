//! Tests of zarch's complex `scal` ports (`../zarch.zig`) against upstream's
//! uncontracted product, bit for bit, on any machine: unit and strided,
//! zero and special parts of `alpha` and `x`, both flags.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const types = rstd.math.kernels.blas.types;
const zarch = @import("../zarch.zig");

const BlasLong = types.BlasLong;

test "zarch's complex scal ports give upstream's uncontracted product, on any machine" {
    inline for (.{ f32, f64 }) |F| {
        const kern = &zarch.Complex(F).k;
        const inf = std.math.inf(F);
        const alphas = [_][2]F{ .{ 0, 0 }, .{ 1.5, 0 }, .{ 0, -0.75 }, .{ 1.25, -0.75 }, .{ -0.0, 2 }, .{ inf, 0.5 } };
        var x: [2 * 3 * 40]F = undefined;
        var x0: [2 * 3 * 40]F = undefined;
        for (alphas) |a| for ([_]BlasLong{ 0, 1 }) |flag| for ([_]usize{ 0, 1, 2, 3, 7, 8, 16, 17, 33 }) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
            check.fillMixed(F, &x0, n + inc);
            if (n > 4) {
                x0[2] = -0.0;
                x0[5] = inf;
                x0[6] = std.math.nan(F);
            }
            x = x0;
            _ = kern(@intCast(n), 0, 0, a[0], a[1], &x, @intCast(inc), &x, 0, &x, flag);
            for (0..n) |e| {
                const f = 2 * e * inc;
                const xr = x0[f];
                const xi = x0[f + 1];
                const zero = a[0] == 0 and a[1] == 0 and flag == 0;
                const want = if (zero) [2]F{ 0, 0 } else [2]F{ a[0] * xr - a[1] * xi, a[0] * xi + a[1] * xr };
                for (0..2) |p| {
                    if (std.math.isNan(want[p]) and std.math.isNan(x[f + p])) continue;
                    try bitwise.expectBits(F, want[p], x[f + p], "zarch scal", n, inc);
                }
            }
        };
    }
}
