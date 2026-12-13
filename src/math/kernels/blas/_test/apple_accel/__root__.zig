//! `apple_accel.zig`'s tests: address independence (level 1; levels 2, 3 and LAPACK), binding, routing, the split over rstd's
//! workers, and special values against rstd's kernels.

test {
    _ = @import("address.zig");
    _ = @import("address_matrix.zig");
    _ = @import("binding.zig");
    _ = @import("routing.zig");
    _ = @import("splits.zig");
    _ = @import("special.zig");
}
