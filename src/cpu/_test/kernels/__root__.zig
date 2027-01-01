//! Functions that `rstdbuild.cpu.addMultiversion` builds once per level for
//! the tests of `rstd.cpu` (`build/__root__.zig`, `_test/dispatch.zig`).

const std = @import("std");
const sysinfo = @import("builtin");

/// The x86-64 level this copy's own features reach, by a feature of each: 1
/// to 4; 0 elsewhere.
pub fn builtLevel() u8 {
    if (comptime sysinfo.target.cpu.arch != .x86_64) return 0;
    const f = sysinfo.target.cpu.features;
    if (comptime std.Target.x86.featureSetHas(f, .avx512f)) return 4;
    if (comptime std.Target.x86.featureSetHas(f, .avx2)) return 3;
    if (comptime std.Target.x86.featureSetHas(f, .sse4_2)) return 2;
    return 1;
}

/// The lanes of `u32` this copy's vectors hold.
pub fn lanes() usize {
    return std.simd.suggestVectorLengthForCpu(u32, sysinfo.target.cpu) orelse 1;
}

/// The sum of `xs`, in vectors as wide as this copy's.
pub fn sum(xs: []const u32) u64 {
    const n = comptime std.simd.suggestVectorLengthForCpu(u32, sysinfo.target.cpu) orelse 1;
    var acc: @Vector(n, u64) = @splat(0);
    var i: usize = 0;
    while (i + n <= xs.len) : (i += n) {
        const v: @Vector(n, u32) = xs[i..][0..n].*;
        acc += @as(@Vector(n, u64), @intCast(v));
    }
    var total: u64 = @reduce(.Add, acc);
    while (i < xs.len) : (i += 1) total += xs[i];
    return total;
}

/// The index of the first element of `xs` above `limit`.
pub fn firstOver(xs: []const u32, limit: u32) error{NotFound}!usize {
    for (xs, 0..) |x, i| if (x > limit) return i;
    return error.NotFound;
}

/// `x` times `k`, of any type: a generic function through `rstd.cpu.call`.
pub fn scaled(comptime T: type, x: T, k: T) T {
    return x * k;
}
