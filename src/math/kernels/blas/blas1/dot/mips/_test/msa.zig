//! Tests of the MSA `dot` ports (`../msa.zig`) against scalar models of
//! upstream's `kernel/mips/{d,c,z}dot_msa.c`, bit for bit, on any machine,
//! under both contraction policies: their blocks as the bits of `n` pick
//! them, the sums each block feeds, the lanes and the tails.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const util = @import("../../../../util.zig");
const msa = @import("../msa.zig");

const Slot = util.Slot;

/// `ddot_msa.c`: blocks of 8, 4, 2 and 1 vectors of two, vector `q` of a
/// block into sum `q % 4`.
fn ddotModel(comptime fuse: bool, n: usize, x: []const f64, incx: usize, y: []const f64, incy: usize) f64 {
    var dot: f64 = 0;
    if (incx != 1 or incy != 1) {
        for (0..n) |i| dot = fma.madd(fuse, f64, y[i * incy], x[i * incx], dot);
        return dot;
    }
    var a: [4][2]f64 = @splat(@splat(0));
    var j: usize = 0;
    var blocks: [80]usize = undefined;
    var nb: usize = 0;
    for (0..n >> 4) |_| {
        blocks[nb] = 8;
        nb += 1;
    }
    for ([_]usize{ 4, 2, 1 }, [_]usize{ 8, 4, 2 }) |b, bit| if (n & bit != 0) {
        blocks[nb] = b;
        nb += 1;
    };
    for (blocks[0..nb]) |b| for (0..b) |q| {
        for (0..2) |l| a[q % 4][l] = fma.madd(fuse, f64, y[2 * j + l], x[2 * j + l], a[q % 4][l]);
        j += 1;
    };
    if (n & 1 != 0) dot = fma.madd(fuse, f64, y[n - 1], x[n - 1], dot);
    for (0..2) |l| dot += a[0][l] + ((a[1][l] + a[2][l]) + a[3][l]);
    return dot;
}

/// `cdot_msa.c` and `zdot_msa.c`: groups of `g` complex numbers, blocks of
/// four groups, then two and one by the bits of `n`, group `q` of a block
/// into pair `q`; then `cdot`'s scalars or `zdot`'s zero-padded half group.
fn cdotModel(comptime F: type, comptime conj: bool, comptime fuse: bool, n: usize, x: []const F, incx: usize, y: []const F, incy: usize) [2]F {
    const g = 16 / @sizeOf(F);
    const op1: F = if (conj) 1 else -1;
    const op2: F = if (conj) -1 else 1;
    var dot: [2]F = .{ 0, 0 };
    const S = struct {
        fn scalar(d: *[2]F, x0: F, x1: F, y0: F, y1: F) void {
            d[0] += fma.madd(fuse, F, x0, y0, op1 * (x1 * y1));
            d[1] += op2 * fma.madd(fuse, F, x1, y0, op2 * (x0 * y1));
        }
    };
    if (F == f32 and (incx != 1 or incy != 1)) {
        for (0..n) |i| S.scalar(&dot, x[2 * i * incx], x[2 * i * incx + 1], y[2 * i * incy], y[2 * i * incy + 1]);
        return dot;
    }
    var re: [4][4]F = @splat(@splat(0));
    var im: [4][4]F = @splat(@splat(0));
    var pairs: [160]usize = undefined;
    var np: usize = 0;
    for (0..n / (4 * g)) |_| for (0..4) |p| {
        pairs[np] = p;
        np += 1;
    };
    if (n & (2 * g) != 0) for (0..2) |p| {
        pairs[np] = p;
        np += 1;
    };
    if (n & g != 0) {
        pairs[np] = 0;
        np += 1;
    }
    const full = np * g;
    if (F == f64 and n & 1 != 0) {
        pairs[np] = 0;
        np += 1;
    }
    for (pairs[0..np], 0..) |p, q| for (0..g) |l| {
        const e = q * g + l;
        const in = e < n;
        const xr: F = if (in) x[2 * e * incx] else 0;
        const xi: F = if (in) x[2 * e * incx + 1] else 0;
        const yr: F = if (in) y[2 * e * incy] else 0;
        const yi: F = if (in) y[2 * e * incy + 1] else 0;
        re[p][l] = fma.madd(fuse, F, xr, yr, re[p][l]);
        re[p][l] = fma.madd(fuse, F, xi * op1, yi, re[p][l]);
        im[p][l] = fma.madd(fuse, F, xi * op2, yr, im[p][l]);
        im[p][l] = fma.madd(fuse, F, xr, yi, im[p][l]);
    };
    if (F == f32) for (full..n) |e| S.scalar(&dot, x[2 * e], x[2 * e + 1], y[2 * e], y[2 * e + 1]);
    var r: [4]F = undefined;
    var m: [4]F = undefined;
    for (0..g) |l| {
        r[l] = re[0][l] + ((re[1][l] + re[2][l]) + re[3][l]);
        m[l] = im[0][l] + ((im[1][l] + im[2][l]) + im[3][l]);
    }
    if (g == 2) {
        dot[0] += r[0] + r[1];
        dot[1] += m[0] + m[1];
    } else {
        dot[0] += ((r[0] + r[1]) + r[2]) + r[3];
        dot[1] += ((m[0] + m[1]) + m[2]) + m[3];
    }
    return dot;
}

const sizes = check.sizes ++ [_]usize{ 128, 129, 250 };
const incs = [_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 }, .{ 3, 2 } };

test "the MSA ddot port sums in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    var x: [check.capacity * 2]f64 = undefined;
    var y: [check.capacity * 2]f64 = undefined;
    inline for (.{ false, true }) |fuse| {
        const kern = msa.With(fuse).entry(.ddot_k);
        for (sizes) |n| for (incs) |inc| {
            if (n * 3 > x.len) continue;
            check.fillMixed(f64, &x, n * 3 + inc[0]);
            check.fillMixed(f64, &y, n * 5 + inc[1]);
            const got = kern(@intCast(n), &x, @intCast(inc[0]), &y, @intCast(inc[1]));
            try bitwise.expectBits(f64, ddotModel(fuse, n, &x, inc[0], &y, inc[1]), got, "ddot", n, inc[0]);
        };
    }
}

test "the MSA cdot and zdot ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ .{ f32, Slot.cdotu_k, false }, .{ f32, Slot.cdotc_k, true }, .{ f64, Slot.zdotu_k, false }, .{ f64, Slot.zdotc_k, true } }) |r| {
        const F = r[0];
        var x: [check.capacity * 2]F = undefined;
        var y: [check.capacity * 2]F = undefined;
        inline for (.{ false, true }) |fuse| {
            const kern = msa.With(fuse).entry(r[1]);
            for (sizes) |n| for (incs) |inc| {
                if (2 * n * 3 > x.len) continue;
                check.fillMixed(F, &x, n * 3 + inc[0]);
                check.fillMixed(F, &y, n * 5 + inc[1]);
                const got = kern(@intCast(n), &x, @intCast(inc[0]), &y, @intCast(inc[1]));
                const want = cdotModel(F, r[2], fuse, n, &x, inc[0], &y, inc[1]);
                try bitwise.expectBits(F, want[0], got.re, @tagName(r[1]), n, inc[0]);
                try bitwise.expectBits(F, want[1], got.im, @tagName(r[1]), n, inc[0]);
            };
        }
    }
}

test "the MSA dot ports are close to a plain sum" {
    var x: [64]f64 = undefined;
    var y: [64]f64 = undefined;
    for (&x, &y, 0..) |*a, *b, i| {
        a.* = @floatFromInt(i % 7);
        b.* = @floatFromInt(i % 5);
    }
    var want: f64 = 0;
    for (x[0..37], y[0..37]) |a, b| want += a * b;
    try std.testing.expectEqual(want, msa.entry(.ddot_k)(37, &x, 1, &y, 1));
    // `zdotc` of 21 numbers: `sum conj(x) * y`
    var wr: f64 = 0;
    var wi: f64 = 0;
    for (0..21) |i| {
        wr += x[2 * i] * y[2 * i] + x[2 * i + 1] * y[2 * i + 1];
        wi += x[2 * i] * y[2 * i + 1] - x[2 * i + 1] * y[2 * i];
    }
    const z = msa.entry(.zdotc_k)(21, &x, 1, &y, 1);
    try std.testing.expectEqual(wr, z.re);
    try std.testing.expectEqual(wi, z.im);
}
