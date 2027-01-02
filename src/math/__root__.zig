//! `rstd.math`: the scalar functions here, then the kernel layer and the
//! high-level domains as they move in (`design.md`, issue #606).

const scalar = @import("scalar.zig");

pub const kernels = @import("kernels/__root__.zig");
pub const fft = @import("fft.zig");
pub const linalg = @import("linalg/__root__.zig");
pub const signal = @import("signal/__root__.zig");
pub const stats = @import("stats/__root__.zig");
pub const trig = @import("trig.zig");
pub const lanes = @import("lanes.zig");
const fsum_ = @import("fsum.zig");
/// The correctly rounded sum of `f64` values.
pub const fsum = fsum_.fsum;
pub const Fsum = fsum_.Fsum;

pub const x87_f64 = scalar.x87_f64;
pub const floor = scalar.floor;
pub const ceil = scalar.ceil;
pub const round = scalar.round;
pub const sin = scalar.sin;
pub const cos = scalar.cos;
pub const tan = scalar.tan;
pub const Fraction = scalar.Fraction;
pub const rationalApprox = scalar.rationalApprox;
pub const safeDivideArgs = scalar.safeDivideArgs;
pub const safeDivide = scalar.safeDivide;
pub const ceilDivide = scalar.ceilDivide;
pub const floorDivide = scalar.floorDivide;
pub const divmod = scalar.divmod;
pub const wrapAngle = scalar.wrapAngle;
pub const sign = scalar.sign;

test {
    _ = scalar;
    _ = lanes;
    // the kernel layer tests: no public name re-exports it now (issue #669)
    _ = kernels;
    _ = fft;
    _ = linalg;
    _ = signal;
    _ = stats;
    _ = trig;
    _ = fsum_;
    _ = @import("_test/scalar.zig");
}
