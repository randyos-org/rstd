//! `rstd.math.stats` (`../design.md`, #613): descriptive statistics over
//! slices: the moments to skewness, kurtosis and the mean absolute deviation
//! through the kernel layer, `zscore`, `RunningMoments`, the median, median
//! absolute deviation and quantiles, histograms, `cov` and `corrcoef`, and
//! random samples.
//!
//! NaN propagates, as in MATLAB, unless a `*With` function's options omit
//! it (`Nan`). `cov` and `corrcoef` take the public layer's views; the
//! forms along a dimension come with N-d arrays.

const rstd = @import("rstd");
const kernels_stats = rstd.math.kernels.stats;
const moments = @import("moments.zig");
const quantiles = @import("quantile.zig");
const histograms = @import("histogram.zig");
const covariance = @import("cov.zig");
const randoms = @import("random.zig");
const zscores = @import("zscore.zig");

pub const Normalize = moments.Normalize;
pub const MomentError = moments.MomentError;
pub const Summation = moments.Summation;
pub const Nan = moments.Nan;
pub const MomentOptions = moments.MomentOptions;
pub const mean = moments.mean;
pub const meanWith = moments.meanWith;
pub const variance = moments.variance;
pub const varianceWith = moments.varianceWith;
pub const stdDev = moments.stdDev;
pub const stdDevWith = moments.stdDevWith;
pub const meanAbsDeviation = moments.meanAbsDeviation;
pub const meanAbsDeviationWith = moments.meanAbsDeviationWith;
pub const skewness = moments.skewness;
pub const skewnessWith = moments.skewnessWith;
pub const kurtosis = moments.kurtosis;
pub const kurtosisWith = moments.kurtosisWith;

pub const ZscoreError = zscores.ZscoreError;
pub const ZscoreIntoError = zscores.ZscoreIntoError;
pub const zscore = zscores.zscore;
pub const zscoreWith = zscores.zscoreWith;
pub const zscoreInto = zscores.zscoreInto;
pub const zscoreIntoWith = zscores.zscoreIntoWith;

pub const RunningMoments = kernels_stats.RunningMoments;

pub const MedianError = quantiles.MedianError;
pub const median = quantiles.median;
pub const MedianOptions = quantiles.MedianOptions;
pub const medianWith = quantiles.medianWith;
pub const medianAbsDeviation = quantiles.medianAbsDeviation;
pub const medianAbsDeviationWith = quantiles.medianAbsDeviationWith;
pub const QuantileMethod = quantiles.QuantileMethod;
pub const QuantileOptions = quantiles.QuantileOptions;
pub const QuantileError = quantiles.QuantileError;
pub const QuantileIntoError = quantiles.QuantileIntoError;
pub const quantile = quantiles.quantile;
pub const quantileWith = quantiles.quantileWith;
pub const quantileInto = quantiles.quantileInto;
pub const quantileIntoWith = quantiles.quantileIntoWith;

pub const Bins = histograms.Bins;
pub const Histogram = histograms.Histogram;
pub const HistogramError = histograms.HistogramError;
pub const HistogramIntoError = histograms.HistogramIntoError;
pub const histogram = histograms.histogram;
pub const histogramInto = histograms.histogramInto;

pub const CovError = covariance.CovError;
pub const cov = covariance.cov;
pub const corrcoef = covariance.corrcoef;

pub const RandomStream = randoms.RandomStream;
pub const uniform = randoms.uniform;
pub const normal = randoms.normal;

test {
    _ = @import("_test/stats.zig");
    _ = @import("_test/nan.zig");
    _ = @import("_test/shape.zig");
    _ = @import("_test/order.zig");
}
