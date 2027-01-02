//! The gemm blocking parameters and Zig kernels (`params/__root__.zig`, `kernel/__root__.zig`),
//! and their tests.

const types = rstd.math.kernels.blas.types;
pub const params = @import("params/__root__.zig");
pub const kernel = @import("kernel/__root__.zig");
const kernels = @import("../kernels.zig");
const check3 = @import("../../_test/blas3/check/__root__.zig");
const Vtable = rstd.math.kernels.blas.Vtable;
const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const driver = @import("../driver/__root__.zig");
const portable = @import("../../portable.zig");
const check = @import("../../_test/check.zig");
const util = @import("../../util.zig");

const BlasLong = types.BlasLong;

/// Points the level-3 slots at the portable kernels (`../kernels.zig`).
pub const installGeneric = kernels.installGeneric;

fn cases(vt: *const Vtable) !void {
    try check3.routineAll(vt, .gemm);
}

test "portable gemm kernels match the wide reference through the driver" {
    var vt: Vtable = .{};
    installGeneric(&vt);
    try cases(&vt);
}

test "every linked core's gemm kernels match the wide reference, where this machine runs them" {
    try check.eachCore(cases);
}

test "every routine over tiles other targets choose: NEON's, 8 x 3 complex" {
    // natively only: the rigs run their own tiles, and the freestanding ones
    // have no room for four more sets of kernels
    if (comptime sysinfo.target.os.tag == .freestanding) return error.SkipZigTest;
    if (check.rig()) return error.SkipZigTest;
    var vt: Vtable = .{};
    portable.install(&vt);
    // `f32` lanes that flush denormals (ARMv7 NEON) would fail the denormal
    // cases; no target chooses vector `f32` tiles there
    if (comptime util.vectorIeee(f32)) {
        kernels.installTile(&vt, f32, .{ .vl = 4, .mv = 4, .nr = 6 });
        kernels.installTile(&vt, std.math.Complex(f32), .{ .vl = 2, .mv = 4, .nr = 3 });
    }
    kernels.installTile(&vt, f64, .{ .vl = 2, .mv = 4, .nr = 6 });
    kernels.installTile(&vt, std.math.Complex(f64), .{ .vl = 1, .mv = 4, .nr = 3 });
    try check3.coreCases(&vt);
}

test "the unrolls are the installed kernels' own after a core's blocking" {
    const K = kernel.Kernels(f32, kernel.geometry(f32));
    var vt: Vtable = .{};
    portable.install(&vt);
    // a core whose object is not linked keeps the portable kernels
    params.installCore(&vt, .x86_64, .skylakex, .{});
    portable.finish(&vt);
    try std.testing.expectEqual(K.unroll_m, vt.sgemm_unroll_m);
    try std.testing.expectEqual(K.unroll_n, vt.sgemm_unroll_n);
    try std.testing.expectEqual(@max(K.unroll_m, K.unroll_n), vt.sgemm_unroll_mn);
}

test "negative or zero blocking falls back to the generic sizes" {
    var vt: Vtable = .{};
    installGeneric(&vt);
    vt.dgemm_p = -7;
    vt.dgemm_q = 0;
    vt.dgemm_r = -100;
    const blk = driver.Blocking.of(f64, &vt);
    try std.testing.expect(blk.p > 0 and blk.q == driver.Blocking.default_q and blk.r == driver.Blocking.default_r);
    try check3.routineCases(f64, &vt, .gemm);
}

test "a packing buffer on the stack is poisoned in tests: a copy that writes nothing shows" {
    const Nop = struct {
        fn copy(_: BlasLong, _: BlasLong, _: [*]f64, _: BlasLong, _: [*]f64) callconv(.c) i32 {
            return 0;
        }
    };
    var vt: Vtable = .{};
    installGeneric(&vt);
    vt.dgemm_itcopy = &Nop.copy;
    var a: [4]f64 = @splat(1);
    var c: [4]f64 = @splat(0);
    try driver.gemm(std.testing.failing_allocator, check3.io, f64, &vt, false, false, .n, 2, 2, 2, 1, &a, 2, &a, 2, 0, &c, 2, 1);
    for (c) |v| try std.testing.expect(std.math.isNan(v));
}

test {
    _ = kernel;
    _ = params;
    _ = @import("small.zig");
    _ = @import("sme2/job.zig");
    _ = @import("sme2/_test/sme2.zig");
}
