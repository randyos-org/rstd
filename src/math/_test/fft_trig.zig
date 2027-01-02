//! `rstd.math.fft`'s trigonometric transforms (#1143) against their
//! definitions at SciPy's unnormalized scale, round trips for every type and
//! normalization, the MDCT, and the errors.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.fft;
const kernels_fft = rstd.math.kernels.fft;
const scalar = @import("../scalar.zig");

const testing = std.testing;
const pi = std.math.pi;

fn fill(comptime T: type, x: []T, seed: u64) void {
    var prng: std.Random.DefaultPrng = .init(seed);
    for (x) |*v| v.* = prng.random().float(T) * 2 - 1;
}

/// SciPy's unnormalized DCT and DST of types I to IV, in f64 loops; `scalar`'s
/// `cos` and `sin`, which x87 code gets right (issue #481).
fn direct(cosine: bool, t: fft.TrigType, x: []const f64, out: []f64) void {
    const n = x.len;
    const nf: f64 = @floatFromInt(n);
    for (out, 0..) |*o, k| {
        const kf: f64 = @floatFromInt(k);
        var s: f64 = 0;
        for (x, 0..) |v, j| {
            const jf: f64 = @floatFromInt(j);
            const sign: f64 = if (k % 2 == 0) 1 else -1;
            s += if (cosine) switch (t) {
                .i => if (j == 0) v else if (j == n - 1) sign * v else 2 * v * scalar.cos(pi * kf * jf / (nf - 1)),
                .ii => 2 * v * scalar.cos(pi * kf * (2 * jf + 1) / (2 * nf)),
                .iii => if (j == 0) v else 2 * v * scalar.cos(pi * (2 * kf + 1) * jf / (2 * nf)),
                .iv => 2 * v * scalar.cos(pi * (2 * kf + 1) * (2 * jf + 1) / (4 * nf)),
            } else switch (t) {
                .i => 2 * v * scalar.sin(pi * (kf + 1) * (jf + 1) / (nf + 1)),
                .ii => 2 * v * scalar.sin(pi * (kf + 1) * (2 * jf + 1) / (2 * nf)),
                .iii => if (j == n - 1) sign * v else 2 * v * scalar.sin(pi * (2 * kf + 1) * (jf + 1) / (2 * nf)),
                .iv => 2 * v * scalar.sin(pi * (2 * kf + 1) * (2 * jf + 1) / (4 * nf)),
            };
        }
        o.* = s;
    }
}

test "dct and dst: every type against its definition, unnormalized" {
    const al = testing.allocator;
    for ([_]usize{ 7, 8 }) |n| {
        const x = try al.alloc(f64, n);
        defer al.free(x);
        fill(f64, x, n);
        const want = try al.alloc(f64, n);
        defer al.free(want);
        for ([_]bool{ true, false }) |cosine| for (std.meta.tags(fft.TrigType)) |t| {
            direct(cosine, t, x, want);
            const got = if (cosine) try fft.dctWith(al, testing.io, f64, x, .{ .type = t }) else try fft.dstWith(al, testing.io, f64, x, .{ .type = t });
            defer al.free(got);
            for (want, got) |w, g| try testing.expectApproxEqAbs(w, g, 1e-12);
        };
        // the plain forms are type II
        const d = try fft.dct(al, testing.io, f64, x);
        defer al.free(d);
        direct(true, .ii, x, want);
        for (want, d) |w, g| try testing.expectApproxEqAbs(w, g, 1e-12);
    }
}

test "idct and idst: round trips, every type and normalization, f32 and f64" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }, .{ 1e-5, 1e-12 }) |T, tol| {
        var x: [9]T = undefined;
        fill(T, &x, 3);
        for ([_]bool{ true, false }) |cosine| for (std.meta.tags(fft.TrigType)) |t| for (std.meta.tags(kernels_fft.Normalization)) |norm| {
            const o: fft.TrigOptions = .{ .type = t, .normalization = norm };
            const y = if (cosine) try fft.dctWith(al, testing.io, T, &x, o) else try fft.dstWith(al, testing.io, T, &x, o);
            defer al.free(y);
            const z = if (cosine) try fft.idctWith(al, testing.io, T, y, o) else try fft.idstWith(al, testing.io, T, y, o);
            defer al.free(z);
            for (x, z) |w, g| try testing.expectApproxEqAbs(w, g, tol);
        };
        const y = try fft.dst(al, testing.io, T, &x);
        defer al.free(y);
        const z = try fft.idst(al, testing.io, T, y);
        defer al.free(z);
        for (x, z) |w, g| try testing.expectApproxEqAbs(w, g, tol);
        const c = try fft.dct(al, testing.io, T, &x);
        defer al.free(c);
        const cz = try fft.idct(al, testing.io, T, c);
        defer al.free(cz);
        for (x, cz) |w, g| try testing.expectApproxEqAbs(w, g, tol);
    }
}

test "mdct against its definition, imdct against the kernel" {
    const al = testing.allocator;
    const n = 8;
    var x: [2 * n]f64 = undefined;
    fill(f64, &x, 5);
    const c = try fft.mdct(al, f64, &x);
    defer al.free(c);
    try testing.expectEqual(@as(usize, n), c.len);
    for (c, 0..) |g, k| {
        var s: f64 = 0;
        for (x, 0..) |v, j| s += v * scalar.cos(pi / @as(f64, n) * (@as(f64, @floatFromInt(j)) + 0.5 + @as(f64, n) / 2) * (@as(f64, @floatFromInt(k)) + 0.5));
        try testing.expectApproxEqAbs(s, g, 1e-12);
    }
    const back = try fft.imdct(al, f64, c);
    defer al.free(back);
    var plan = try kernels_fft.ModifiedCosineTransform(f64).init(al, n);
    defer plan.deinit(al);
    const scratch = try al.alloc(f64, plan.scratchLen());
    defer al.free(scratch);
    var want: [2 * n]f64 = undefined;
    try plan.backward(&want, c, scratch);
    try testing.expectEqualSlices(f64, &want, back);
}

test "errors: empty input, a one-point DCT-I, odd MDCT lengths" {
    const al = testing.allocator;
    try testing.expectError(error.ZeroLength, fft.dct(al, testing.io, f64, &.{}));
    try testing.expectError(error.LengthTooShort, fft.dctWith(al, testing.io, f64, &.{1}, .{ .type = .i }));
    try testing.expectError(error.ZeroLength, fft.mdct(al, f64, &.{}));
    try testing.expectError(error.OddLength, fft.mdct(al, f64, &.{ 1, 2, 3, 4, 5 }));
    try testing.expectError(error.OddLength, fft.mdct(al, f64, &.{ 1, 2, 3, 4, 5, 6 }));
    try testing.expectError(error.OddLength, fft.imdct(al, f64, &.{ 1, 2, 3 }));
}
