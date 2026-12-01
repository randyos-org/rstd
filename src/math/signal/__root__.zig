//! `rstd.math.signal` (`../design.md`, #612), for audio first: window
//! functions (`kernels.dsp`'s), the STFT and uniformly partitioned
//! convolution over `kernels.fft`, and whole-signal convolution and
//! correlation over `kernels.dsp` (#1191).

const dsp = @import("../kernels/dsp/__root__.zig");
const stft = @import("stft.zig");
const streaming = @import("convolve.zig");
const convolution = @import("convolution.zig");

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

test {
    _ = stft;
    _ = streaming;
    _ = @import("_test/convolution.zig");
}
