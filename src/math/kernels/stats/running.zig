//! Streaming mean and variance, and the merge of two runs (#1157).

/// The variance's divisor: `n - 1` (MATLAB's default) or `n`. A sample of
/// one has variance 0 either way, as MATLAB's `var`.
pub const Normalize = enum { sample, population };

/// Streaming mean and variance (Welford's update). Its bits differ from
/// `rstd.math.stats`' `mean` and `variance`.
pub fn RunningMoments(comptime F: type) type {
    if (@typeInfo(F) != .float) @compileError("rstd.math.kernels.stats: " ++ @typeName(F) ++ " is not a float type");
    return struct {
        count: u64 = 0,
        avg: F = 0,
        /// Sum of squared deviations from `avg`.
        m2: F = 0,

        const Self = @This();

        pub fn push(self: *Self, x: F) void {
            self.count += 1;
            const d = x - self.avg;
            self.avg += d / @as(F, @floatFromInt(self.count));
            self.m2 += d * (x - self.avg);
        }

        /// Adds `other`'s run to this one, as for the runs of two threads:
        /// Chan, Golub and LeVeque's pairwise update ("Updating formulae and
        /// a pairwise algorithm for computing sample variances", Stanford
        /// STAN-CS-79-773, 1979). With `δ` the means' difference, the mean
        /// moves by `δ · n_b / n` and `m2` gains `δ² · n_a · n_b / n`.
        pub fn merge(self: *Self, other: Self) void {
            if (other.count == 0) return;
            if (self.count == 0) {
                self.* = other;
                return;
            }
            const na: F = @floatFromInt(self.count);
            const nb: F = @floatFromInt(other.count);
            self.count += other.count;
            const n: F = @floatFromInt(self.count);
            const d = other.avg - self.avg;
            self.avg += d * (nb / n);
            self.m2 += other.m2 + d * d * (na * nb / n);
        }

        pub fn mean(self: Self) error{EmptyInput}!F {
            if (self.count == 0) return error.EmptyInput;
            return self.avg;
        }

        pub fn variance(self: Self, normalize: Normalize) error{EmptyInput}!F {
            if (self.count == 0) return error.EmptyInput;
            const d = switch (normalize) {
                .sample => if (self.count == 1) return 0 else self.count - 1,
                .population => self.count,
            };
            return self.m2 / @as(F, @floatFromInt(d));
        }
    };
}
