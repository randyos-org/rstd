//! `rstd.math.kernels.dsp` (`../../design.md`, #612): vector and signal
//! primitives, vDSP's: the window functions, scalar operations on vectors
//! (#1178, #1180) and spectra (#1182).

const window_ = @import("window.zig");
const vector = @import("vector.zig");
const spectrum = @import("spectrum.zig");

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

test {
    _ = window_;
    _ = @import("_test/vector.zig");
    _ = @import("_test/spectrum.zig");
}
