//! `rstd.math.kernels.dsp` (`../../design.md`, #612): vector and signal
//! primitives, vDSP's: the window functions, scalar operations on vectors
//! (#1178, #1180), spectra (#1182), series (#1184), filters (#1186) and
//! direct convolution (#1188).

const window_ = @import("window.zig");
const vector = @import("vector.zig");
const spectrum = @import("spectrum.zig");
const series = @import("series.zig");
const filter = @import("filter.zig");
const convolution = @import("convolve.zig");

pub const Symmetry = window_.Symmetry;
pub const Window = window_.Window;
pub const WindowError = window_.Error;
pub const window = window_.window;

pub const Error = vector.Error;
pub const addScalar = vector.addScalar;
pub const divideByScalar = vector.divideByScalar;
pub const negate = vector.negate;
pub const clip = vector.clip;
pub const multiplyAdd = vector.multiplyAdd;
pub const fill = vector.fill;
pub const ramp = vector.ramp;
pub const linspace = vector.linspace;
pub const reverse = vector.reverse;

pub const DecibelScale = spectrum.DecibelScale;
pub const absSquared = spectrum.absSquared;
pub const toDecibels = spectrum.toDecibels;
pub const splitComplex = spectrum.splitComplex;
pub const joinComplex = spectrum.joinComplex;

pub const InterpolateError = series.InterpolateError;
pub const cumulativeSum = series.cumulativeSum;
pub const evaluatePolynomial = series.evaluatePolynomial;
pub const interpolateLinear = series.interpolateLinear;

pub const BiquadSection = filter.BiquadSection;
pub const BiquadError = filter.BiquadError;
pub const biquad = filter.biquad;
pub const DecimateError = filter.DecimateError;
pub const decimate = filter.decimate;
pub const decimateOutputs = filter.outputs;
pub const UpfirdnError = filter.UpfirdnError;
pub const upfirdn = filter.upfirdn;
pub const upfirdnOutputs = filter.upfirdnOutputs;

pub const ConvolutionMode = convolution.ConvolutionMode;
pub const ConvolveError = convolution.ConvolveError;
pub const convolutionLength = convolution.convolutionLength;
pub const convolutionStart = convolution.convolutionStart;
pub const convolve = convolution.convolve;
pub const correlate = convolution.correlate;

test {
    _ = window_;
    _ = @import("_test/vector.zig");
    _ = @import("_test/spectrum.zig");
    _ = @import("_test/series.zig");
    _ = @import("_test/filter.zig");
    _ = @import("_test/convolve.zig");
}
