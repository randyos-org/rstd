//! `selectNth` against a sort for every `k`: random, tied, sorted and
//! reversed data, NaNs, integers, and adversarial orders.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../blas/_test/check.zig");
const sort = rstd.sort;
const select = @import("../select.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;

/// `selectNth(x, k)` against `sorted[k]`, and `x` split around it.
fn expectSelect(comptime T: type, x: []T, sorted: []const T, k: usize) !void {
    const lessThan = sort.order(T, .ascend);
    const got = try stats.selectNth(T, x, k);
    const same = if (@typeInfo(T) == .float) (std.math.isNan(got) and std.math.isNan(sorted[k])) or got == sorted[k] else got == sorted[k];
    if (!same) {
        std.debug.print("selectNth {s} n={d} k={d}: {any}, want {any}\n", .{ @typeName(T), x.len, k, got, sorted[k] });
        return error.TestUnexpectedResult;
    }
    try testing.expectEqualSlices(u8, std.mem.asBytes(&got), std.mem.asBytes(&x[k]));
    for (x[0..k]) |e| try testing.expect(!lessThan({}, got, e));
    for (x[k + 1 ..]) |e| try testing.expect(!lessThan({}, e, got));
}

fn everyK(comptime T: type, data: []const T) !void {
    const al = testing.allocator;
    const sorted = try al.dupe(T, data);
    defer al.free(sorted);
    sort.sort(T, sorted, .ascend);
    const x = try al.alloc(T, data.len);
    defer al.free(x);
    for (0..data.len) |k| {
        @memcpy(x, data);
        try expectSelect(T, x, sorted, k);
    }
}

test "selectNth: every k against a sort" {
    const al = testing.allocator;
    for ([_]usize{ 1, 2, 3, 8, 16, 17, 31, 64, 65, 200, 1100, 3000 }) |n| {
        const x = try al.alloc(f64, n);
        defer al.free(x);
        check.fill(f64, x, n);
        try everyK(f64, x);
        // ties
        check.fillSeq(f64, x, n);
        try everyK(f64, x);
        // sorted and reversed
        for (x, 0..) |*v, i| v.* = @floatFromInt(i);
        try everyK(f64, x);
        std.mem.reverse(f64, x);
        try everyK(f64, x);
        // all equal
        @memset(x, 2);
        try everyK(f64, x);
    }
}

test "selectNth: NaNs last, integers, f32" {
    const nan = std.math.nan(f32);
    try everyK(f32, &[_]f32{ 3, nan, -1, 7, nan, 0, 2, 2, nan, 5, -4, 9, 1, 1, 8, 6, 3, 2, nan, 0 });
    var ints: [500]i32 = undefined;
    var prng: std.Random.DefaultPrng = .init(5);
    for (&ints) |*v| v.* = prng.random().intRangeAtMost(i32, -50, 50);
    try everyK(i32, &ints);
    var bytes: [300]u8 = undefined;
    for (&bytes, 0..) |*v, i| v.* = @intCast((i * 37) % 251);
    try everyK(u8, &bytes);
}

test "selectNth: organ pipe and sawtooth orders, large enough for the fallback" {
    const al = testing.allocator;
    const n = 1 << 14;
    const x = try al.alloc(i64, n);
    defer al.free(x);
    // organ pipe: up then down
    for (x, 0..) |*v, i| v.* = @intCast(if (i < n / 2) i else n - i);
    const sorted = try al.dupe(i64, x);
    defer al.free(sorted);
    sort.sort(i64, sorted, .ascend);
    const y = try al.alloc(i64, n);
    defer al.free(y);
    for ([_]usize{ 1, n / 3, n / 2, n - 2 }) |k| {
        @memcpy(y, x);
        try expectSelect(i64, y, sorted, k);
    }
    // sawtooth, few distinct values
    for (x, 0..) |*v, i| v.* = @intCast(i % 17);
    @memcpy(sorted, x);
    sort.sort(i64, sorted, .ascend);
    for ([_]usize{ 1, n / 3, n / 2, n - 2 }) |k| {
        @memcpy(y, x);
        try expectSelect(i64, y, sorted, k);
    }
}

test "selectNth: k out of range" {
    var x = [_]f64{ 1, 2, 3 };
    try testing.expectError(error.IndexOutOfRange, stats.selectNth(f64, &x, 3));
    try testing.expectError(error.IndexOutOfRange, stats.selectNth(f64, x[0..0], 0));
}

test "selectNth: the deterministic fallback from the start" {
    select.test_rounds = 0;
    defer select.test_rounds = null;
    const al = testing.allocator;
    for ([_]usize{ 17, 100, 1025, 2000 }) |n| {
        const x = try al.alloc(f64, n);
        defer al.free(x);
        check.fill(f64, x, n + 1);
        try everyK(f64, x);
        check.fillSeq(f64, x, n);
        try everyK(f64, x);
    }
    // past 128 Ki, the ninthers' last spacing
    const big = try al.alloc(i32, 140 * 1024);
    defer al.free(big);
    var prng: std.Random.DefaultPrng = .init(9);
    for (big) |*v| v.* = prng.random().int(i32);
    const sorted = try al.dupe(i32, big);
    defer al.free(sorted);
    sort.sort(i32, sorted, .ascend);
    const y = try al.alloc(i32, big.len);
    defer al.free(y);
    for ([_]usize{ 1, big.len / 2, big.len - 2 }) |k| {
        @memcpy(y, big);
        try expectSelect(i32, y, sorted, k);
    }
}

/// `selectEach(x, ks)` against `sorted` at every index of `ks`.
fn expectEach(comptime T: type, data: []const T, sorted: []const T, ks: []const usize) !void {
    const al = testing.allocator;
    const x = try al.dupe(T, data);
    defer al.free(x);
    select.selectEach(T, x, ks);
    for (ks) |k| try testing.expectEqualSlices(u8, std.mem.asBytes(&sorted[k]), std.mem.asBytes(&x[k]));
}

test "selectEach: index sets against a sort" {
    const al = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(11);
    const r = prng.random();
    var ks: [40]usize = undefined;
    for ([_]usize{ 1, 2, 5, 17, 64, 300, 2000 }) |n| {
        const x = try al.alloc(f64, n);
        defer al.free(x);
        for (0..2) |seed| {
            if (seed == 0) check.fill(f64, x, n) else check.fillSeq(f64, x, n);
            const sorted = try al.dupe(f64, x);
            defer al.free(sorted);
            sort.sort(f64, sorted, .ascend);
            // every index, the ends, neighbors, and random sets
            const all = try al.alloc(usize, n);
            defer al.free(all);
            for (all, 0..) |*k, i| k.* = i;
            try expectEach(f64, x, sorted, all);
            try expectEach(f64, x, sorted, if (n > 1) &.{ 0, n - 1 } else &.{0});
            if (n > 2) try expectEach(f64, x, sorted, &.{ n / 2 - 1, n / 2 });
            for (0..20) |_| {
                var m: usize = 0;
                for (0..n) |i| {
                    if (m == ks.len) break;
                    if (r.uintLessThan(usize, n) < ks.len / 2) {
                        ks[m] = i;
                        m += 1;
                    }
                }
                try expectEach(f64, x, sorted, ks[0..m]);
            }
        }
    }
}
