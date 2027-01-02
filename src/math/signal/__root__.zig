//! `rstd.math.signal` (`../design.md`, #612), for audio first: window
//! functions (`kernels.dsp`'s), the STFT and uniformly partitioned
//! convolution over `kernels.fft`, and whole-signal convolution and
//! correlation (#1191), IIR filtering (#1196) and rational resampling
//! (#1198) over `kernels.dsp`.

const rstd = @import("rstd");
const dsp = rstd.math.kernels.dsp;
const stft = @import("stft.zig");
const streaming = @import("convolve.zig");
const convolution = @import("convolution.zig");
const filtering = @import("filter.zig");
const resampling = @import("resample.zig");

pub const Symmetry = dsp.Symmetry;
pub const Window = dsp.Window;
pub const WindowError = dsp.WindowError;
pub const window = dsp.window;

pub const Stft = stft.Stft;
pub const StftInitError = stft.InitError;
pub const StftError = stft.Error;

pub const Convolver = streaming.Convolver;
pub const ConvolverInitError = streaming.InitError;
pub const ConvolverError = streaming.Error;

pub const ConvolutionMode = convolution.ConvolutionMode;
pub const ConvolveError = convolution.ConvolveError;
pub const ConvolveOptions = convolution.ConvolveOptions;
pub const convolve = convolution.convolve;
pub const convolveWith = convolution.convolveWith;
pub const correlate = convolution.correlate;
pub const correlateWith = convolution.correlateWith;

pub const BiquadSection = filtering.BiquadSection;
pub const FilterError = filtering.FilterError;
pub const FilterOptions = filtering.FilterOptions;
pub const filter = filtering.filter;
pub const filterWith = filtering.filterWith;

pub const ResampleError = resampling.ResampleError;
pub const resample = resampling.resample;

test {
    _ = stft;
    _ = streaming;
    _ = @import("_test/convolution.zig");
    _ = @import("_test/fft_convolution.zig");
    _ = @import("_test/filter.zig");
    _ = @import("_test/resample.zig");
}
