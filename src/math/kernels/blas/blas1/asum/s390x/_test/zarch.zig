//! Tests of zarch's `asum` and `sum` ports (`../zarch.zig`) against scalar
//! models of upstream's `kernel/zarch/{s,d,c,z}{asum,sum}.c`, bit for bit,
//! on any machine: whole blocks and the rest, unit and strided, special
//! values among the elements.

const std = @import("std");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const zarch = @import("../zarch.zig");

fn model(comptime F: type, comptime complex: bool, comptime abs: bool, n: usize, x: []const F, inc: usize) F {
    const f = struct {
        fn f(v: F) F {
            return if (abs) @abs(v) else v;
        }
    }.f;
    const W = 16 / @sizeOf(F);
    const block = 256 / @sizeOf(F);
    const w: usize = if (complex) 2 else 1;
    var s: F = 0;
    var i: usize = 0;
    if (inc == 1) {
        const n1 = n - n % (block / w);
        if (n1 > 0) {
            // sum `q % 8`, lane `l`, over the 16-byte vectors `q` in order
            var a: [8][4]F = @splat(@splat(0));
            for (0..n1 * w / W) |q| for (0..W) |l| {
                a[q % 8][l] += f(x[q * W + l]);
            };
            var t = a[0];
            for (1..8) |q| for (0..W) |l| {
                t[l] += a[q][l];
            };
            s = if (W == 2) t[0] + t[1] else (t[0] + t[1]) + (t[2] + t[3]);
        }
        i = n1;
    } else if (!complex) {
        var s1: F = 0;
        var s2: F = 0;
        while (i + 4 <= n) : (i += 4) {
            s1 += f(x[i * inc]);
            s2 += f(x[(i + 1) * inc]);
            s1 += f(x[(i + 2) * inc]);
            s2 += f(x[(i + 3) * inc]);
        }
        s = s1 + s2;
    }
    while (i < n) : (i += 1) {
        const e = i * inc * w;
        s += if (complex) f(x[e]) + f(x[e + 1]) else f(x[e]);
    }
    return s;
}

test "zarch's asum and sum ports add in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ f32, f64 }) |F| inline for (.{ false, true }) |complex| inline for (.{ false, true }) |abs| {
        const kern = &zarch.Sum(F, complex, abs).k;
        var x: [2 * 3 * 300]F = undefined;
        for ([_]usize{ 0, 1, 3, 4, 7, 15, 16, 17, 31, 32, 33, 63, 64, 65, 100, 128, 129, 200, 257, 300 }) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
            check.fillMixed(F, &x, n * 3 + inc);
            if (n > 10) {
                x[3] = -0.0;
                x[7] = std.math.inf(F);
                x[9] = -std.math.inf(F);
            }
            const want = model(F, complex, abs, n, &x, inc);
            const got = kern(@intCast(n), &x, @intCast(inc));
            try bitwise.expectBits(F, want, got, if (abs) "asum" else "sum", n, inc);
        };
    };
}

test "zarch's asum and sum ports return 0 for an empty or non-positive stride" {
    var x = [_]f64{ 1, 2, 3, 4 };
    try std.testing.expectEqual(@as(f64, 0), zarch.Sum(f64, false, true).k(0, &x, 1));
    try std.testing.expectEqual(@as(f64, 0), zarch.Sum(f64, false, false).k(4, &x, 0));
    try std.testing.expectEqual(@as(f64, 0), zarch.Sum(f64, true, true).k(2, &x, -1));
}
