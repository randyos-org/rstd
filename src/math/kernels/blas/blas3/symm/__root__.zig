//! The `symm` and `hemm` packing copies (`kernel.zig`), and tests of both
//! routines.

pub const kernel = @import("kernel.zig");
const check3 = @import("../../_test/blas3/check/__root__.zig");
const Vtable = rstd.math.kernels.blas.Vtable;
const check = @import("../../_test/check.zig");
const portable = @import("../../portable.zig");
const gk = @import("../gemm/kernel/__root__.zig");
const std = @import("std");
const rstd = @import("rstd");

fn cases(vt: *const Vtable) !void {
    try check3.routineAll(vt, .symm);
    try check3.routineAll(vt, .hemm);
}

test "portable symm and hemm match the wide reference through the driver" {
    var vt: Vtable = .{};
    portable.install(&vt);
    try cases(&vt);
}

test "every linked core's symm and hemm match the wide reference, where this machine runs them" {
    try check.eachCore(cases);
}

fn packsAsSource(comptime E: type) !void {
    const n = 23;
    var a: [n * n]E = undefined;
    for (&a, 0..) |*v, i| v.* = if (@typeInfo(E) == .array) .{ @floatFromInt(i), @floatFromInt(1000 + i) } else @floatFromInt(i);
    var want: [n * n]E = undefined;
    var got: [n * n]E = undefined;
    for ([_]bool{ false, true }) |upper| for ([_]bool{ false, true }) |herm| for ([_]usize{ 1, 4, 6, 8 }) |u| {
        for (0..9) |x| for (0..9) |y| {
            const src: kernel.Source(E) = .{ .a = &a, .ld = n, .x = x, .y = y, .upper = upper, .herm = herm };
            gk.packWith(E, u, 11, 13, &want, src);
            gk.packSymmetric(E, upper, herm, u, 11, 13, &got, &a, n, x, y);
            try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(want[0 .. 11 * 13]), std.mem.sliceAsBytes(got[0 .. 11 * 13]));
        };
    };
}

test "packSymmetric packs Source's values" {
    try packsAsSource(f32);
    try packsAsSource(f64);
    try packsAsSource([2]f32);
    try packsAsSource([2]f64);
}
