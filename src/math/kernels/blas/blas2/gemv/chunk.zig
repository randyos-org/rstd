//! The `dummy1` values `blas2/ops.zig`'s `gemvKAs` passes a gemv kernel
//! besides 0; only `vortexm4`'s SME2 kernels (`sme2/`) read them. Here, not
//! in `ops.zig`, so the kernel objects build without the library's root.

const types = @import("../../types.zig");

const BlasLong = types.BlasLong;

/// One chunk of a threaded call (issue #1050).
pub const threaded: BlasLong = 1;

/// A call between a routine's own vector work, which the SME2 kernels run on
/// NEON with the same bits (issue #1467).
pub const between: BlasLong = 2;
