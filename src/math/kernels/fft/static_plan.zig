//! `fft.StaticPlan` and `StaticRealPlan`: `Plan` and `RealPlan` for a
//! comptime `n`, built at comptime by their own `initOwn` (factors,
//! twiddles, Bluestein's and pffft's tables) with a `ComptimeAllocator`, so
//! a value `.{}` needs no allocator; the mixed radix passes unroll. They
//! choose by `n` alone, never vDSP or `Plan`'s split, so their bits are
//! rstd's own plain plans'.
//! A large `n` costs compile time.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const complex_plan = @import("plan.zig");
const real_plan = @import("real_plan.zig");
const ComptimeAllocator = @import("ComptimeAllocator.zig");

const Io = std.Io;
const Complex = std.math.Complex;
const Direction = fft.Direction;
const BatchLayout = fft.BatchLayout;
const BatchLayouts = fft.BatchLayouts;
const Normalization = fft.Normalization;

pub fn StaticPlan(comptime n: usize, comptime T: type) type {
    if (n == 0) @compileError("rstd.math.kernels.fft.StaticPlan: n is 0");
    return struct {
        const Self = @This();
        const C = Complex(T);
        const P = complex_plan.Plan(T);
        const plan: P = build(P, n);

        pub fn scratchLen(_: Self) usize {
            return plan.scratch_len;
        }

        pub fn transform(_: Self, io: Io, data: []C, scratch: []C, direction: Direction, layout: BatchLayout, normalization: Normalization) fft.TransformError!void {
            return plan.transformFixed(plan, io, data, scratch, direction, layout, normalization);
        }

        /// `out` and `in` must not overlap.
        pub fn transformInto(_: Self, io: Io, out: []C, in: []const C, scratch: []C, direction: Direction, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return plan.transformIntoFixed(plan, io, out, in, scratch, direction, layouts, normalization);
        }
    };
}

pub fn StaticRealPlan(comptime n: usize, comptime T: type) type {
    if (n == 0) @compileError("rstd.math.kernels.fft.StaticRealPlan: n is 0");
    return struct {
        const Self = @This();
        const C = Complex(T);
        const P = real_plan.RealPlan(T);
        const plan: P = build(P, n);

        pub fn scratchLen(_: Self) usize {
            return plan.scratch_len;
        }

        pub fn forward(_: Self, io: Io, out: []C, in: []const T, scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return plan.forwardFixed(plan, io, out, in, scratch, layouts, normalization);
        }

        /// As `RealPlan.backward`, the imaginary parts at 0 (and `n / 2`) ignored.
        pub fn backward(_: Self, io: Io, out: []T, in: []const C, scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return plan.backwardFixed(plan, io, out, in, scratch, layouts, normalization);
        }

        /// As `RealPlan`'s: f32 at pffft's sizes only.
        pub fn forwardUnordered(_: Self, out: []T, in: []const T, scratch: []T) fft.UnorderedError!void {
            return plan.forwardUnordered(out, in, scratch);
        }

        pub fn convolveAccumulate(_: Self, acc: []T, a: []const T, b: []const T, scale: T) fft.UnorderedError!void {
            return plan.convolveAccumulate(acc, a, b, scale);
        }

        pub fn backwardUnordered(_: Self, out: []T, in: []const T, scratch: []T) fft.UnorderedError!void {
            return plan.backwardUnordered(out, in, scratch);
        }
    };
}

/// `P.initOwn(n)` at comptime, its tables frozen into constants.
fn build(comptime P: type, comptime n: usize) P {
    comptime {
        // twiddles, Bluestein's transform of `b_k` and pffft's setup
        @setEvalBranchQuota(@min(std.math.maxInt(u32), 100_000 + 2_000 * n));
        var p = P.initOwn(ComptimeAllocator{}, n) catch |e| @compileError("rstd.math.kernels.fft: a static plan: " ++ @errorName(e));
        p.freeze();
        return p;
    }
}
