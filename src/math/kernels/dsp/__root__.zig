//! `rstd.math.kernels.dsp` (`../../design.md`, #612): vector and signal
//! primitives, vDSP's: the window functions and scalar operations on
//! vectors (#1178, #1180).

const window_ = @import("window.zig");
const vector = @import("vector.zig");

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

test {
    _ = window_;
    _ = @import("_test/vector.zig");
}
