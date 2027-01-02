//! Tests of the MSA `scal` ports (`../msa.zig`) against upstream's
//! `kernel/mips/{s,d}scal_msa.c`, bit for bit, on any machine: `x * alpha`
//! per element, but zeros for a zero `alpha` with flag 0.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const types = rstd.math.kernels.blas.types;
const util = @import("../../../../util.zig");
const msa = @import("../msa.zig");

const Slot = util.Slot;

test "the MSA scal ports give upstream's bits, signed zeros included, on any machine" {
    inline for (.{ .{ f32, Slot.sscal_k }, .{ f64, Slot.dscal_k } }) |r| {
        const F = r[0];
        const kern = msa.entry(r[1]);
        var x: [check.capacity]F = undefined;
        var orig: [check.capacity]F = undefined;
        for ([_]F{ 1.5, -0.75, 0, -0.0 }) |alpha| for ([_]types.BlasLong{ 0, 1 }) |flag| {
            for (check.sizes) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
                check.fillMixed(F, &orig, n * 5 + inc);
                for (orig[0..n], 0..) |*v, i| switch (i % 7) {
                    1 => v.* = -std.math.inf(F),
                    3 => v.* = std.math.nan(F),
                    5 => v.* = -v.*,
                    else => {},
                };
                x = orig;
                _ = kern(@intCast(n), 0, 0, alpha, &x, @intCast(inc), &x, 0, &x, flag);
                for (0..x.len) |i| {
                    const touched = i % inc == 0 and i / inc < n;
                    const want: F = if (!touched) orig[i] else if (alpha == 0 and flag == 0) 0 else orig[i] * alpha;
                    // a NaN's payload may differ between MSA and the FPU
                    if (std.math.isNan(want) and std.math.isNan(x[i])) continue;
                    try bitwise.expectBits(F, want, x[i], @tagName(r[1]), n, inc);
                }
            };
        };
    }
}
