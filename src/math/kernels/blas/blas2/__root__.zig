//! BLAS Level 2 (matrix-vector) routines.
//!
//! One directory per kernel-backed routine, holding its portable kernels and
//! tests; `interface.zig`, `triangular.zig`, `banded.zig` and `rank.zig` are
//! the checks and drivers in front of them (the OpenBLAS `interface/` and
//! `driver/level2/` code).

pub const banded = @import("banded.zig");
pub const gemv = @import("gemv/__root__.zig");
pub const ger = @import("ger/__root__.zig");
pub const hemv = @import("hemv/__root__.zig");
pub const interface = @import("interface.zig");
/// The public routines, on slices and strided views, over the core files.
pub const api = @import("api.zig");
pub const rank = @import("rank.zig");
pub const symv = @import("symv/__root__.zig");
pub const triangular = @import("triangular.zig");

const rstd = @import("rstd");
const Vtable = rstd.math.kernels.blas.Vtable;

/// Points the vtable at every level-2 routine's portable kernels, where it has
/// them.
pub fn installGeneric(vt: *Vtable) void {
    inline for (.{ gemv, ger, hemv, symv }) |r| {
        if (@hasDecl(r, "installGeneric")) r.installGeneric(vt);
    }
}

const zigstd = rstd.zigstd;

test {
    zigstd.testRefAllDecls(@This());
}
