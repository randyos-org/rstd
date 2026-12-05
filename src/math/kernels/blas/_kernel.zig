//! Root of a per-core BLAS kernel object (see `build/blaskern.zig`).
//!
//! The build compiles this file once per group of cores that share compile
//! flags, with that group's CPU features, and links the result into anything
//! that uses `rstd`. `blaskernel_options.cores` names the cores whose kernels
//! this object exports; `fuse_fma_set`/`fuse_fma` carry the group's
//! contraction policy where the reference's flags fix one (see `fma.zig`).
//!
//! It is one root for every architecture: the registry it exports through is
//! chosen by the target (`kernels/__root__.zig`).

const std = @import("std");
const sysinfo = @import("builtin");
const opts = @import("blaskernel_options");
const fma = @import("fma.zig");

const kernels = @import("kernels/__root__.zig").ForArch(sysinfo.target.cpu.arch);

/// Read by `fma.zig`, and by the fork's compiler: up to `f64` where the
/// group's flags fuse, nothing where they don't, else the target's default.
pub const std_float_options: fma.FloatOptions = if (opts.fuse_fma_set)
    .{ .fuse_mul_add_bits = if (opts.fuse_fma) 64 else 0 }
else
    .{};

/// Read by `fma.zig`: whether `madd.fmt` fuses, in a group that fuses and
/// holds only the Loongson 3A cores; the P5600's rounds the product.
pub const blas_fused_madd: bool = opts.fuse_fma_set and opts.fuse_fma and loongson: {
    for (opts.cores) |name| if (!std.mem.startsWith(u8, name, "loongson")) break :loongson false;
    break :loongson true;
};

/// Read by `cpu/osinfo.zig`: this object does not know whether the program
/// links libc.
pub const blaskernel_object = true;

comptime {
    @setEvalBranchQuota(1_000_000);
    for (opts.cores) |name| kernels.exportCore(std.meta.stringToEnum(kernels.Core, name).?);
}
