//! Tests: `laqtr`'s four systems by their residuals, on quasi-triangular
//! `T` with 2 x 2 blocks, and a singular `T`'s perturbed pivot.

const std = @import("std");
const check = @import("../../blas/_test/check.zig");
const lq = @import("../laqtr.zig");

const testing = std.testing;

/// An upper quasi-triangular `T` in Schur canonical form: 2 x 2 blocks
/// (equal diagonal, off-diagonals of opposite sign) where `pair` says.
fn quasi(comptime F: type, n: usize, seed: u64, t: []F) void {
    check.fill(F, t, seed);
    for (0..n) |j| for (j + 1..n) |i| {
        t[i + j * n] = 0;
    };
    var j: usize = 0;
    while (j < n) : (j += 1) {
        t[j + j * n] = 2 + @abs(t[j + j * n]);
        if (j + 1 < n and j % 3 == 1) {
            t[j + 1 + (j + 1) * n] = t[j + j * n];
            t[j + (j + 1) * n] = 1 + @abs(t[j + (j + 1) * n]);
            t[j + 1 + j * n] = -0.5;
            j += 1;
        }
    }
}

/// `B`'s `(i, k)`: its first row `b`, else `w` on the diagonal.
fn bEntry(comptime F: type, b: []const F, w: F, i: usize, k: usize) F {
    if (i == 0) return b[k];
    return if (i == k) w else 0;
}

/// `max |op(T + s i B) z - scale r|` over the rows, `s` -1 with `trans`, else 1.
fn residual(comptime F: type, trans: bool, real: bool, n: usize, t: []const F, b: []const F, w: F, z: []const F, r: []const F, scale: F) F {
    var worst: F = 0;
    for (0..n) |i| {
        var re: F = 0;
        var im: F = 0;
        for (0..n) |k| {
            const tik = if (trans) t[k + i * n] else t[i + k * n];
            re += tik * z[k];
            if (!real) im += tik * z[n + k];
        }
        if (!real) {
            const s: F = if (trans) -1 else 1;
            for (0..n) |k| {
                const bik = if (trans) bEntry(F, b, w, k, i) else bEntry(F, b, w, i, k);
                re -= s * bik * z[n + k];
                im += s * bik * z[k];
            }
        }
        worst = @max(worst, @abs(re - scale * r[i]));
        if (!real) worst = @max(worst, @abs(im - scale * r[n + i]));
    }
    return worst;
}

test "laqtr: op(T) p = scale c and the complex system, both transposes" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |F| for ([_]usize{ 1, 2, 3, 5, 8 }) |n| for ([_]bool{ false, true }) |trans| for ([_]bool{ true, false }) |real| {
        const t = try al.alloc(F, n * n);
        defer al.free(t);
        quasi(F, n, n * 11 + 1, t);
        const b = try al.alloc(F, n);
        defer al.free(b);
        check.fill(F, b, n + 3);
        const w: F = 0.75;
        const r = try al.alloc(F, 2 * n);
        defer al.free(r);
        check.fill(F, r, n + 5);
        const x = try al.dupe(F, r);
        defer al.free(x);
        const work = try al.alloc(F, n);
        defer al.free(work);
        const out = lq.laqtr(F, trans, real, n, t, n, b, w, x, work);
        try testing.expect(!out.perturbed);
        try testing.expect(out.scale > 0 and out.scale <= 1);
        const tol = 50 * @as(F, @floatFromInt(n)) * std.math.floatEps(F) * 10;
        const res = residual(F, trans, real, n, t, b, w, x, r, out.scale);
        if (res > tol) {
            check.say("laqtr {s} n {d} trans {} real {}: residual {e}\n", .{ @typeName(F), n, trans, real, res });
            return error.TestUnexpectedResult;
        }
    };
}

test "laqtr: a zero pivot is raised to smin and reported" {
    var t = [_]f64{ 1, 0, 2, 0 };
    var x = [_]f64{ 1, 1 };
    var work: [2]f64 = undefined;
    const out = lq.laqtr(f64, false, true, 2, &t, 2, &[_]f64{}, 0, &x, &work);
    try testing.expect(out.perturbed);
    for (x) |v| try testing.expect(std.math.isFinite(v));
}
