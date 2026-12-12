//! `../qz_real_blocked.zig`'s blocked real QZ against the unblocked one:
//! the real generalized Schur form, `Q (S, P) Zᵀ = (H, T)`, and the
//! eigenvalues.

const std = @import("std");
const sysinfo = @import("builtin");
const check = @import("../../blas/_test/check.zig");
const pencil = @import("pencil.zig");
const gghrd_reduce = @import("../gghrd.zig");
const qz_real = @import("../qz_real.zig");
const qz_real_blocked = @import("../qz_real_blocked.zig");

const testing = std.testing;
const C = std.math.Complex(f64);

fn blockedCase(comptime F: type, n: usize, zero_diag: bool) !void {
    const al = testing.allocator;
    const buf = try al.alloc(F, 8 * n * n);
    defer al.free(buf);
    const a0 = buf[0 .. n * n];
    const b0 = buf[n * n .. 2 * n * n];
    const h = buf[2 * n * n .. 3 * n * n];
    const t = buf[3 * n * n .. 4 * n * n];
    const q = buf[4 * n * n .. 5 * n * n];
    const z = buf[5 * n * n .. 6 * n * n];
    const h2 = buf[6 * n * n .. 7 * n * n];
    const t2 = buf[7 * n * n ..];
    check.fill(F, a0, n);
    check.fill(F, b0, 2 * n);
    for (0..n) |j| for (j + 1..n) |i| {
        b0[i + j * n] = 0;
    };
    if (zero_diag) b0[n / 2 + n / 2 * n] = 0;
    // to Hessenberg-triangular form, `Q` and `Z` from it
    @memcpy(h, a0);
    @memcpy(t, b0);
    try gghrd_reduce.gghrd(F, .from_identity, .from_identity, n, 0, n, h, n, t, n, q, n, z, n);
    @memcpy(h2, h);
    @memcpy(t2, t);
    const w = try al.alloc(F, 6 * n);
    defer al.free(w);
    try qz_real_blocked.hgeqz(al, check.io, F, .schur_form, .accumulate, .accumulate, n, 0, n, h, n, t, n, w[0..n], w[n .. 2 * n], w[2 * n .. 3 * n], q, n, z, n);
    // `P` triangular with a nonnegative diagonal, `S` quasi-triangular
    var j: usize = 0;
    while (j < n) {
        for (j + 1..n) |i| try testing.expectEqual(0, t[i + j * n]);
        try testing.expect(t[j + j * n] >= 0);
        const pair = w[n + j] != 0;
        for ((if (pair) j + 2 else j + 1)..n) |i| try testing.expectEqual(0, h[i + j * n]);
        if (pair) {
            try testing.expect(j + 1 < n and w[n + j] > 0 and w[n + j + 1] < 0);
            // `P`'s block diagonal; column `j + 1` below the block
            try testing.expectEqual(0, t[j + (j + 1) * n]);
            try testing.expect(t[j + 1 + (j + 1) * n] >= 0);
            for (j + 2..n) |i| {
                try testing.expectEqual(0, t[i + (j + 1) * n]);
                try testing.expectEqual(0, h[i + (j + 1) * n]);
            }
        }
        j += if (pair) 2 else 1;
    }
    const tol = 60 * @as(F, @floatFromInt(n * n)) * std.math.floatEps(F);
    try testing.expect(pencil.unitary(F, n, q) <= tol);
    try testing.expect(pencil.unitary(F, n, z) <= tol);
    try testing.expect(pencil.residual(F, n, q, h, z, a0) <= tol * 4);
    try testing.expect(pencil.residual(F, n, q, t, z, b0) <= tol * 4);
    // the eigenvalues as the unblocked QZ's
    var none = [_]F{0};
    try qz_real.hgeqzReal(check.io, F, .eigenvalues, .none, .none, n, 0, n, h2, n, t2, n, w[3 * n .. 4 * n], w[4 * n .. 5 * n], w[5 * n ..], &none, 1, &none, 1);
    if (zero_diag) {
        var infinite: usize = 0;
        for (w[2 * n .. 3 * n]) |x| {
            if (@abs(x) <= tol) infinite += 1;
        }
        try testing.expect(infinite >= 1);
    }
    // in the chordal metric, `|α β2 - α2 β| / (|(α, β)| |(α2, β2)|)`, as
    // near-infinite eigenvalues (a tiny `β`) differ hugely in the plain one
    for (0..n) |k| {
        const x = C.init(w[k], w[n + k]);
        const y: f64 = w[2 * n + k];
        var best: f64 = std.math.inf(f64);
        for (0..n) |k2| {
            const x2 = C.init(w[3 * n + k2], w[4 * n + k2]);
            const y2: f64 = w[5 * n + k2];
            const num = x.mul(C.init(y2, 0)).sub(x2.mul(C.init(y, 0))).magnitude();
            best = @min(best, num / (std.math.hypot(x.magnitude(), y) * std.math.hypot(x2.magnitude(), y2)));
        }
        try testing.expect(best <= @sqrt(std.math.floatEps(F)) * 1e2);
    }
}

/// The orders tried: 150 too where floats are in hardware, as soft float
/// passed the rigs' silent hour in that case (issue #1393).
const orders: []const usize = if (sysinfo.target.abi.float() == .soft) &.{ 80, 120 } else &.{ 80, 120, 150 };

test "blocked real QZ: the real generalized Schur form and the unblocked QZ's eigenvalues, n = 80 to 150" {
    inline for (.{ f64, f32 }) |F| {
        // 150: f32 filled the form with NaNs before #960
        for (orders) |n| {
            try blockedCase(F, n, false);
            try blockedCase(F, n, true);
        }
    }
}
