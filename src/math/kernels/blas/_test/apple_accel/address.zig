//! No address dependence (design.md): with Accelerate routing on, the
//! level-1 routines give the same bits wherever their operands sit
//! (`apple_accel/address.zig`, issue #1055).

const std = @import("std");
const types = @import("../../types.zig");
const blas = @import("../../__root__.zig");
const l1 = @import("../../blas1/interface.zig");
const accel = @import("../../apple_accel.zig");
const zigstd = @import("../../../../../zigstd.zig");
const check = @import("../check.zig");
const routing_test = @import("routing.zig");

const Complex32 = types.Complex32;
const Complex64 = types.Complex64;
const isComplex = types.isComplex;
const val = routing_test.val;

const Routine = enum { dot, dotc, asum, nrm2, rot, rotm, axpy, axpby, scal };

/// Each routine's output bits over `n` elements of `x` and `y`, hashed.
fn digests(comptime T: type, n: usize, x: []T, y: []T, x0: []const T, y0: []const T) ![std.meta.tags(Routine).len]u64 {
    const io = check.io;
    const m: isize = @intCast(n);
    var out: [std.meta.tags(Routine).len]u64 = @splat(0);
    inline for (comptime std.meta.tags(Routine), 0..) |r, i| {
        @memcpy(x, x0);
        @memcpy(y, y0);
        var h: std.hash.Wyhash = .init(0);
        switch (r) {
            .dot => h.update(std.mem.asBytes(&try l1.dot(io, T, m, x.ptr, 1, y.ptr, 1))),
            .dotc => if (comptime isComplex(T)) h.update(std.mem.asBytes(&try l1.dotc(io, T, m, x.ptr, 1, y.ptr, 1))),
            .asum => h.update(std.mem.asBytes(&try l1.asum(io, T, m, x.ptr, 1))),
            .nrm2 => h.update(std.mem.asBytes(&try l1.nrm2(io, T, m, x.ptr, 1))),
            .rot => try l1.rot(io, T, m, x.ptr, 1, y.ptr, 1, 0.6, 0.8),
            .rotm => if (comptime !isComplex(T)) {
                var param = [5]T{ -1, 0.5, 0.25, -0.25, 0.75 };
                try l1.rotm(io, T, m, x.ptr, 1, y.ptr, 1, &param);
            },
            .axpy => try l1.axpy(io, T, m, val(T, 1.5, -0.5), x.ptr, 1, y.ptr, 1),
            .axpby => try l1.axpby(io, T, m, val(T, 1.5, -0.5), x.ptr, 1, val(T, 0.5, 0.25), y.ptr, 1),
            .scal => try l1.scal(io, T, m, val(T, 1.5, -0.5), x.ptr, 1),
        }
        h.update(std.mem.sliceAsBytes(x));
        h.update(std.mem.sliceAsBytes(y));
        out[i] = h.final();
    }
    return out;
}

fn offsets(comptime T: type, n: usize) !void {
    const al = zigstd.testAllocator;
    const xb = try al.alignedAlloc(T, .@"64", n + 8);
    defer al.free(xb);
    const yb = try al.alignedAlloc(T, .@"64", n + 8);
    defer al.free(yb);
    const x0 = try al.alloc(T, 2 * n);
    defer al.free(x0);
    check.fill(T, x0, n * 7 + 1);
    const want = try digests(T, n, xb[0..n], yb[0..n], x0[0..n], x0[n..]);
    for (1..8) |off| {
        const yo = (3 * off) % 8;
        const got = try digests(T, n, xb[off..][0..n], yb[yo..][0..n], x0[0..n], x0[n..]);
        for (got, want, 0..) |g, w, i| if (g != w) {
            check.say("{s} n {d}: {t} at offsets {d} and {d}: ", .{ @typeName(T), n, std.meta.tags(Routine)[i], off, yo });
            return error.TestUnexpectedResult;
        };
    }
}

test "level 1 routed to Accelerate gives the same bits at any operand offset" {
    _ = blas.vtable();
    const was = accel.routing();
    defer _ = accel.route(was);
    if (!accel.route(true)) return error.SkipZigTest;
    inline for (.{ f32, f64, Complex32, Complex64 }) |T| {
        for ([_]usize{ 1, 2, 3, 5, 7, 8, 13, 16, 31, 64, 100, 257 }) |n| try offsets(T, n);
    }
}
