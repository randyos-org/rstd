//! Random samples into a slice, over `kernels.stats`' streams (#1154): the
//! bits depend on the seed and the lengths only.

const std = @import("std");
const rstd = @import("rstd");
const kernels_stats = rstd.math.kernels.stats;

const Io = std.Io;

/// A seeded stream (`kernels.stats.RandomStream`): `.init(seed)`.
pub const RandomStream = kernels_stats.RandomStream;

/// `out` filled uniform on `[lo, hi)` (NumPy's `Generator.uniform`); `R`
/// is `f32` or `f64`. `rng` moves on, so the next call draws new samples.
pub fn uniform(io: Io, comptime R: type, rng: *RandomStream, lo: R, hi: R, out: []R) Io.Cancelable!void {
    return kernels_stats.uniform(io, R, rng, lo, hi, .of(out));
}

/// `out` filled normal with mean `mean` and standard deviation `sd`
/// (NumPy's `Generator.normal`), as `uniform`.
pub fn normal(io: Io, comptime R: type, rng: *RandomStream, mean: R, sd: R, out: []R) Io.Cancelable!void {
    return kernels_stats.normal(io, R, rng, mean, sd, .of(out));
}
