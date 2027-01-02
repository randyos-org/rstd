//! No address dependence (design.md): with Accelerate routing on, the
//! level-1 routines give the same bits wherever their operands sit
//! (`apple_accel/address.zig`, issues #1055, #1070). Each operand sits at
//! chosen element offsets of a page-aligned buffer, so a pass never rests on
//! where the allocator put it.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const blas = rstd.math.kernels.blas;
const l1 = @import("../../blas1/interface/__root__.zig");
const accel = @import("../../apple_accel/__root__.zig");
const zigstd = rstd.zigstd;
const check = @import("../check.zig");
const routing_test = @import("routing.zig");

const Complex32 = types.Complex32;
const Complex64 = types.Complex64;
const isComplex = types.isComplex;
const val = routing_test.val;

/// Element offsets tried: every one within 32 bytes (Accelerate's
/// dependence seen on x86_64 went by the address modulo 32), then a cache
/// line on, an odd one and one near a page's end.
pub const offsets = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 16, 61, 509 };

/// A page-aligned buffer holding `len` elements at any of `offsets`.
pub fn Placed(comptime T: type) type {
    return struct {
        const Self = @This();
        buf: []align(4096) T,
        len: usize,

        pub fn init(al: std.mem.Allocator, len: usize) !Self {
            return .{ .buf = try al.alignedAlloc(T, .fromByteUnits(4096), len + offsets[offsets.len - 1]), .len = len };
        }

        pub fn deinit(p: Self, al: std.mem.Allocator) void {
            al.free(p.buf);
        }

        /// The operand at element offset `off`, filled from `src`.
        pub fn at(p: Self, off: usize, src: []const T) []T {
            const s = p.buf[off..][0..p.len];
            @memcpy(s, src);
            return s;
        }
    };
}

const Routine = enum { dot, dotc, dsdot, asum, nrm2, rot, rotm, axpy, axpby, scal };

/// Routine `r`'s output bits over `x` and `y`, hashed.
fn digest(comptime T: type, comptime r: Routine, x: []T, y: []T) !u64 {
    const io = check.io;
    const m: isize = @intCast(x.len);
    var h: std.hash.Wyhash = .init(0);
    switch (r) {
        .dot => h.update(std.mem.asBytes(&try l1.dot(io, T, m, x.ptr, 1, y.ptr, 1))),
        .dotc => if (comptime isComplex(T)) h.update(std.mem.asBytes(&try l1.dotc(io, T, m, x.ptr, 1, y.ptr, 1))),
        .dsdot => if (T == f32) h.update(std.mem.asBytes(&try l1.dsdot(io, m, x.ptr, 1, y.ptr, 1))),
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
    return h.final();
}

/// Every pair of `offsets` for `x` and `y` against both at 0; true if one
/// differed, each such routine reported once.
fn grid(comptime T: type, n: usize, moved: *[std.meta.tags(Routine).len]bool) !void {
    const al = zigstd.testAllocator;
    const xb: Placed(T) = try .init(al, n);
    defer xb.deinit(al);
    const yb: Placed(T) = try .init(al, n);
    defer yb.deinit(al);
    const src = try al.alloc(T, 2 * n);
    defer al.free(src);
    check.fillMixed(T, src, n * 7 + 1);
    inline for (comptime std.meta.tags(Routine), 0..) |r, i| {
        const want = try digest(T, r, xb.at(0, src[0..n]), yb.at(0, src[n..]));
        for (offsets) |ox| for (offsets) |oy| {
            if (moved[i]) break;
            if (try digest(T, r, xb.at(ox, src[0..n]), yb.at(oy, src[n..])) != want) {
                moved[i] = true;
                check.say("{s} {t} n {d}: x at {d}, y at {d}\n", .{ @typeName(T), r, n, ox, oy });
            }
        };
    }
}

test "level 1 routed to Accelerate gives the same bits at any operand offset" {
    _ = blas.vtable();
    const was = accel.routing();
    defer _ = accel.route(was);
    if (!accel.route(true)) return error.SkipZigTest;
    var any = false;
    inline for (.{ f32, f64, Complex32, Complex64 }) |T| {
        var moved: [std.meta.tags(Routine).len]bool = @splat(false);
        for ([_]usize{ 1, 2, 3, 5, 7, 8, 13, 16, 31, 64, 100, 257 }) |n| try grid(T, n, &moved);
        for (moved) |b| any = any or b;
    }
    if (any) return error.TestUnexpectedResult;
}
