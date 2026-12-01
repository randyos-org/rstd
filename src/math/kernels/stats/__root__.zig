//! `rstd.math.kernels.stats` (`../../design.md`): summary-statistics
//! kernels, MKL's VS: the deviation sums (#605, #1152) and central moments
//! (#1145), the median absolute deviation (#1148), the running moments,
//! histogram counts, random numbers (#1154) and selection (#1158).

const deviation = @import("deviation.zig");
const running = @import("running.zig");
const histogram = @import("histogram.zig");
const mad = @import("mad.zig");
const random = @import("random.zig");
const select = @import("select.zig");

pub const Nan = deviation.Nan;
pub const DeviationSums = deviation.DeviationSums;
pub const deviationSums = deviation.deviationSums;
pub const CentralMomentSums = deviation.CentralMomentSums;
pub const centralMoments = deviation.centralMoments;
pub const AbsDeviationSum = deviation.AbsDeviationSum;
pub const absDeviationSum = deviation.absDeviationSum;

pub const MadError = mad.MadError;
pub const medianAbsDeviation = mad.medianAbsDeviation;

pub const SelectError = select.SelectError;
pub const selectNth = select.selectNth;

pub const RandomStream = random.RandomStream;
pub const uniform = random.uniform;
pub const normal = random.normal;

pub const Normalize = running.Normalize;
pub const RunningMoments = running.RunningMoments;

pub const Bins = histogram.Bins;
pub const Histogram = histogram.Histogram;
pub const HistogramIntoError = histogram.HistogramIntoError;
pub const histogramInto = histogram.histogramInto;
pub const checkBins = histogram.checkBins;
pub const bin = histogram.bin;

test {
    _ = @import("_test/deviation.zig");
    _ = @import("_test/central.zig");
    _ = @import("_test/absolute.zig");
    _ = @import("_test/mad.zig");
    _ = @import("_test/random.zig");
    _ = @import("_test/running.zig");
    _ = @import("_test/select.zig");
    _ = @import("_test/histogram.zig");
}
