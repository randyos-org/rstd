//! Tests of P5600's MSA `rot` ports (`../msa.zig`) against upstream's
//! `kernel/mips/{s,d,c,z}rot_msa.c`, bit for bit, on any machine, under both
//! contraction policies: each branch on `c` and `s`, unit and strided, with
//! signed zeros, infinities and NaN among the elements.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const util = @import("../../../../util.zig");
const msa = @import("../msa.zig");

const Slot = util.Slot;

/// Upstream's result for one float pair: its branches in order.
fn model(comptime F: type, comptime fuse: bool, swap_strided: bool, unit: bool, x: F, y: F, c: F, s: F) [2]F {
    if (c == 0 and s == 0) return .{ 0, 0 };
    if (c == 1 and s == 1) return .{ x + y, y - x };
    if (s == 0) return .{ c * x, c * y };
    if (c == 0 and (unit or swap_strided)) return .{ s * y, -(s * x) };
    return .{ fma.madd(fuse, F, c, x, s * y), fma.madd(fuse, F, c, y, -(s * x)) };
}

fn expectSame(comptime F: type, want: F, got: F, what: []const u8, n: usize, inc: usize) !void {
    // a NaN's payload may differ between MSA and the FPU
    if (std.math.isNan(want) and std.math.isNan(got)) return;
    try bitwise.expectBits(F, want, got, what, n, inc);
}

test "P5600's MSA rot ports give upstream's bits on every branch, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ .{ f32, Slot.srot_k, 1 }, .{ f64, Slot.drot_k, 1 }, .{ f32, Slot.csrot_k, 2 }, .{ f64, Slot.zdrot_k, 2 } }) |r| {
        const F = r[0];
        const w = r[2];
        const cs = [_][2]F{ .{ 0, 0 }, .{ -0.0, 0 }, .{ 0.6, 0 }, .{ 0, 0.8 }, .{ -0.0, -0.8 }, .{ 0.6, 0.8 }, .{ 1, 1 }, .{ -0.6, 0.8 } };
        inline for (.{ false, true }) |fuse| {
            const kern = msa.With(fuse).entry(r[1]);
            var x: [check.capacity * 2]F = undefined;
            var y: [check.capacity * 2]F = undefined;
            var x0: [check.capacity * 2]F = undefined;
            var y0: [check.capacity * 2]F = undefined;
            for (cs) |p| for (check.sizes) |n| for ([_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 } }) |inc| {
                check.fillMixed(F, &x0, n * 3 + inc[0]);
                check.fillMixed(F, &y0, n * 5 + inc[1]);
                for (0..x0.len) |i| switch (i % 11) {
                    2 => x0[i] = -0.0,
                    5 => y0[i] = std.math.inf(F),
                    7 => x0[i] = -std.math.inf(F),
                    9 => y0[i] = std.math.nan(F),
                    else => {},
                };
                x = x0;
                y = y0;
                _ = kern(@intCast(n), &x, @intCast(inc[0]), &y, @intCast(inc[1]), p[0], p[1]);
                const unit = inc[0] == 1 and inc[1] == 1;
                for (0..n) |e| for (0..w) |l| {
                    const ix = e * inc[0] * w + l;
                    const iy = e * inc[1] * w + l;
                    const want = model(F, fuse, r[1] == .zdrot_k, unit, x0[ix], y0[iy], p[0], p[1]);
                    try expectSame(F, want[0], x[ix], @tagName(r[1]), n, inc[0]);
                    try expectSame(F, want[1], y[iy], @tagName(r[1]), n, inc[1]);
                };
            };
        }
    }
}
