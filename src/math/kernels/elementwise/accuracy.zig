//! The `*With` forms' choice of algorithm (#1255).

/// Which algorithm a `*With` form runs, as MKL's VM modes (`VML_HA`,
/// `VML_LA`) and Arm optimized-routines' `ha/` and `la/` name them.
pub const Accuracy = enum {
    /// The plain function's path and accuracy (`std.math`'s, about 1 ulp).
    high,
    /// A vector polynomial (`low/`), within each function's stated bound, for
    /// `f32` and `f64` where the target fuses multiply-adds; `high`'s path
    /// for other types and targets.
    low,
};
