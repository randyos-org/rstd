//! The `*With` forms (issue #1482): the plain forms' bits on every test `Io`,
//! twice each, the second on blocks the first left in the cache.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const lapack = rstd.math.kernels.lapack;
const ScratchCache = rstd.math.kernels.blas.ScratchCache;
const check = @import("../../blas/_test/check.zig");
const bitwise = @import("../../blas/_test/bitwise.zig");
const test_io = @import("../../blas/_test/io.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const testing = std.testing;

fn same(comptime T: type, what: []const u8, want: []const T, got: []const T) !void {
    if (bitwise.sameBits(T, want, got)) return;
    std.debug.print("{s} {s}: the cached form differs\n", .{ @typeName(T), what });
    return error.TestUnexpectedResult;
}

/// A diagonally dominant Hermitian `n` by `n` matrix.
fn dominant(comptime T: type, a: []T, n: usize) void {
    check.fill(T, a, 7);
    for (0..n) |j| {
        for (0..j) |i| a[j + i * n] = if (comptime isComplex(T)) a[i + j * n].conjugate() else a[i + j * n];
        a[j + j * n] = check.val(T, @floatFromInt(4 * n), 0);
    }
}

fn factors(comptime T: type, io: Io) !void {
    const al = testing.allocator;
    var cache: ScratchCache = .init(al);
    defer cache.deinit();
    const n = 150;
    const a0 = try al.alloc(T, n * n);
    defer al.free(a0);
    const x = try al.alloc(T, n * n);
    defer al.free(x);
    const y = try al.alloc(T, n * n);
    defer al.free(y);
    const c = try al.alloc(T, n * n);
    defer al.free(c);
    dominant(T, a0, n);
    var p1: [n]usize = undefined;
    var p2: [n]usize = undefined;
    var t1: [n]T = undefined;
    var t2: [n]T = undefined;
    @memcpy(x, a0);
    _ = try lapack.getrf(al, io, T, n, n, x, n, &p1);
    for (0..2) |_| {
        @memcpy(y, a0);
        _ = try lapack.getrfWith(&cache, io, T, n, n, y, n, &p2);
        try same(T, "getrf", x, y);
        try testing.expectEqualSlices(usize, &p1, &p2);
    }
    @memcpy(x, a0);
    try lapack.potrf(al, io, T, .u, n, x, n);
    for (0..2) |_| {
        @memcpy(y, a0);
        try lapack.potrfWith(&cache, io, T, .u, n, y, n);
        try same(T, "potrf", x, y);
    }
    @memcpy(x, a0);
    try lapack.geqrf(al, io, T, n, n, x, n, &t1);
    for (0..2) |_| {
        @memcpy(y, a0);
        try lapack.geqrfWith(&cache, io, T, n, n, y, n, &t2);
        try same(T, "geqrf", x, y);
        try same(T, "geqrf tau", &t1, &t2);
    }
    @memcpy(c, a0);
    try lapack.ormqr(al, io, T, .l, .n, n, n, n, x, n, &t1, c, n);
    for (0..2) |_| {
        @memcpy(y, a0);
        try lapack.ormqrWith(&cache, io, T, .l, .n, n, n, n, x, n, &t1, y, n);
        try same(T, "ormqr", c, y);
    }
    try testing.expect(cache.kept() > 0);
}

fn spectra(comptime T: type, io: Io) !void {
    const al = testing.allocator;
    var cache: ScratchCache = .init(al);
    defer cache.deinit();
    const n = 60;
    var a0: [n * n]T = undefined;
    var x: [n * n]T = undefined;
    var y: [n * n]T = undefined;
    var ul1: [n * n]T = undefined;
    var ul2: [n * n]T = undefined;
    var v1: [n * n]T = undefined;
    var v2: [n * n]T = undefined;
    var s1: [n]Float(T) = undefined;
    var s2: [n]Float(T) = undefined;
    check.fill(T, &a0, 9);
    x = a0;
    try lapack.gesdd(al, io, T, .leading, n, n, &x, n, &s1, &ul1, n, &v1, n);
    for (0..2) |_| {
        y = a0;
        try lapack.gesddWith(&cache, io, T, .leading, n, n, &y, n, &s2, &ul2, n, &v2, n);
        try same(Float(T), "gesdd s", &s1, &s2);
        try same(T, "gesdd u", &ul1, &ul2);
        try same(T, "gesdd vt", &v1, &v2);
    }
    dominant(T, &a0, n);
    x = a0;
    try lapack.syevd(al, io, T, .compute, .u, n, &x, n, &s1);
    for (0..2) |_| {
        y = a0;
        try lapack.syevdWith(&cache, io, T, .compute, .u, n, &y, n, &s2);
        try same(Float(T), "syevd w", &s1, &s2);
        try same(T, "syevd z", &x, &y);
    }
}

fn eachType(_: void, io: Io) !void {
    inline for (.{ f64, types.Complex64 }) |T| {
        try factors(T, io);
        try spectra(T, io);
    }
}

test "LAPACK's *With forms give the plain forms' bits on every Io, on reused blocks" {
    try test_io.eachTestIo({}, eachType);
}

/// A function's parameter types, null where generic: `param_types` in Zig
/// 0.18, `params` in 0.17.
fn paramTypes(comptime F: type) []const ?type {
    const info = @typeInfo(F).@"fn";
    if (@hasField(@TypeOf(info), "param_types")) return info.param_types;
    var out: [info.params.len]?type = undefined;
    for (info.params, &out) |p, *o| o.* = p.type;
    const final = out;
    return &final;
}

test "each *With export takes its plain routine's parameters after the cache" {
    @setEvalBranchQuota(100_000);
    comptime var forms = 0;
    inline for (comptime std.meta.declarations(lapack)) |d| {
        // a name in Zig 0.18, a `Declaration` in 0.17
        const name = comptime if (@TypeOf(d) == [:0]const u8) d else d.name;
        if (comptime !std.mem.endsWith(u8, name, "With")) continue;
        const with = comptime paramTypes(@TypeOf(@field(lapack, name)));
        const plain = comptime paramTypes(@TypeOf(@field(lapack, name[0 .. name.len - 4])));
        try testing.expectEqual(plain.len, with.len);
        try testing.expect(with[0].? == *ScratchCache);
        inline for (plain[1..], with[1..]) |p, w| try testing.expect(p == w);
        forms += 1;
    }
    try testing.expectEqual(99, forms);
}
