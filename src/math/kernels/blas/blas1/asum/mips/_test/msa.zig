//! Tests of the MSA `asum` ports (`../msa.zig`) against scalar models of
//! upstream's `kernel/mips/{s,d,c,z}asum_msa.c`, bit for bit, on any machine:
//! their blocks of 16, 8, 4, 2 and 1 vectors as each file's bits of `n`
//! pick them, the four sums, the lanes and the tails.

const std = @import("std");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const util = @import("../../../../util.zig");
const msa = @import("../msa.zig");

const Slot = util.Slot;

const max_lanes = 4;

/// Upstream's sums over `nv` vectors of `lanes` floats, `f` their lanes in
/// order: blocks of 16 vectors while `nv >> 4` lasts, then 8, 4, 2 and 1 by
/// the bits of `nv`, vector `q` of a block into sum `q % 4`; added as
/// `sum_abs0 += sum_abs1 + sum_abs2 + sum_abs3`.
fn model(comptime F: type, lanes: usize, nv: usize, f: []const F) [max_lanes]F {
    var a: [4][max_lanes]F = @splat(@splat(0));
    var j: usize = 0;
    var blocks: [64]usize = undefined;
    var nb: usize = 0;
    for (0..nv >> 4) |_| {
        blocks[nb] = 16;
        nb += 1;
    }
    for ([_]usize{ 8, 4, 2, 1 }) |b| if (nv & b != 0) {
        blocks[nb] = b;
        nb += 1;
    };
    for (blocks[0..nb]) |b| for (0..b) |q| {
        for (0..lanes) |k| a[q % 4][k] += @abs(f[j * lanes + k]);
        j += 1;
    };
    var s: [max_lanes]F = undefined;
    for (0..lanes) |k| s[k] = a[0][k] + ((a[1][k] + a[2][k]) + a[3][k]);
    return s;
}

/// `x`'s `count` elements of `w` floats at stride `inc`, packed.
fn gather(comptime F: type, out: []F, x: []const F, count: usize, w: usize, inc: usize) []F {
    for (0..count) |i| for (0..w) |c| {
        out[i * w + c] = x[i * inc * w + c];
    };
    return out[0 .. count * w];
}

/// Each file's lanes and tail, from `f`, the meaningful floats in order.
fn want(comptime slot: Slot, n: usize, inc: usize, f: anytype) @TypeOf(f[0]) {
    const F = @TypeOf(f[0]);
    switch (slot) {
        .sasum_k, .casum_k => {
            if (slot == .casum_k and inc != 1) {
                const v = model(F, 2, n, f);
                return v[0] + v[1];
            }
            const len = f.len;
            const v = model(F, 4, len / 4, f);
            var s: F = 0;
            for (len - len % 4..len) |i| s += @abs(f[i]);
            for (0..4) |k| s += v[k];
            return s;
        },
        .dasum_k => {
            if (inc != 1) return model(F, 1, n, f)[0];
            const v = model(F, 2, n / 2, f);
            var s: F = 0;
            if (n & 1 != 0) s += @abs(f[n - 1]);
            return s + (v[0] + v[1]);
        },
        .zasum_k => {
            const v = model(F, 2, n, f);
            return v[0] + v[1];
        },
        else => unreachable,
    }
}

test "the MSA asum ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ .{ f32, Slot.sasum_k, 1 }, .{ f64, Slot.dasum_k, 1 }, .{ f32, Slot.casum_k, 2 }, .{ f64, Slot.zasum_k, 2 } }) |r| {
        const F = r[0];
        const w = r[2];
        const kern = msa.entry(r[1]);
        var x: [check.capacity * 2]F = undefined;
        var packed_buf: [check.capacity * 2]F = undefined;
        for (check.sizes ++ [_]usize{ 128, 129, 250 }) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
            if (n * inc * w > x.len) continue;
            check.fillMixed(F, &x, n * 7 + inc);
            const f = gather(F, &packed_buf, &x, n, w, inc);
            const got = kern(@intCast(n), &x, @intCast(inc));
            try bitwise.expectBits(F, want(r[1], n, inc, f), got, @tagName(r[1]), n, inc);
            // and close to the plain sum, relative to it (mixed magnitudes)
            var plain: f64 = 0;
            for (f) |v| plain += @abs(@as(f64, v));
            try std.testing.expectApproxEqRel(plain, @as(f64, got), @as(f64, check.tolerance(F, 2 * n)));
        };
    }
}

test "the MSA asum ports sum 16 elements, where upstream's strided and zasum paths return 0" {
    inline for (.{ .{ f64, Slot.dasum_k, 16 }, .{ f32, Slot.casum_k, 32 }, .{ f64, Slot.zasum_k, 32 } }) |r| {
        var x: [64]r[0] = @splat(-1);
        try std.testing.expectEqual(@as(r[0], r[2]), msa.entry(r[1])(16, &x, 2));
    }
}
