//! The arm64 `rot` kernels' stride-2 paths (`ld2`, #1471) against the
//! same kernels at stride 3, which take upstream's element loop: the same
//! bits, special values and signed zeros included, and the gaps untouched;
//! the strided `scal` and `axpy` loops against a call an element.

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const Vtable = rstd.math.kernels.blas.Vtable;
const check = @import("../check.zig");

/// Each length around the four- and two-element steps and their tails.
const sizes = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 13, 16, 17, 33, 64, 65 };
const cap = 65 * 3;

/// Mixed magnitudes with infinities, NaNs and signed zeros sprinkled in.
fn fill(comptime F: type, r: std.Random, x: []F) void {
    for (x) |*v| v.* = switch (r.uintLessThan(u8, 12)) {
        0 => std.math.inf(F),
        1 => -std.math.inf(F),
        2 => std.math.nan(F),
        3 => -0.0,
        4 => 0.0,
        5 => std.math.floatTrueMin(F),
        else => std.math.ldexp(r.float(F) * 2 - 1, r.intRangeAtMost(i32, -20, 20)),
    };
}

fn bits(comptime F: type, x: F) if (F == f32) u32 else u64 {
    return @bitCast(x);
}

/// `x` (stride 2) holds what `y` (stride 3) does at each element, and the
/// elements between are `x0`'s.
fn expectSame(comptime F: type, n: usize, x: []const F, y: []const F, x0: []const F) !void {
    for (0..cap) |i| {
        const want = if (i % 2 == 0 and i / 2 < n) y[i / 2 * 3] else x0[i];
        try std.testing.expectEqual(bits(F, want), bits(F, x[i]));
    }
}

fn checkRot(comptime F: type, kern: anytype, r: std.Random) !void {
    const cs = [_][2]F{ .{ 0.8, -0.6 }, .{ 0, 1 }, .{ 1, 0 }, .{ -0.0, -0.0 }, .{ std.math.inf(F), 0.5 } };
    for (sizes) |n| for (cs) |p| {
        var x2: [cap]F = undefined;
        var y2: [cap]F = undefined;
        var x3: [cap]F = undefined;
        var y3: [cap]F = undefined;
        fill(F, r, &x2);
        fill(F, r, &y2);
        const x0 = x2;
        const y0 = y2;
        for (0..n) |i| {
            x3[3 * i] = x2[2 * i];
            y3[3 * i] = y2[2 * i];
        }
        _ = kern(@intCast(n), &x2, 2, &y2, 2, p[0], p[1]);
        _ = kern(@intCast(n), &x3, 3, &y3, 3, p[0], p[1]);
        try expectSame(F, n, &x2, &x3, &x0);
        try expectSame(F, n, &y2, &y3, &y0);
    };
}

fn checkAll(vt: *const Vtable) !void {
    var prng: std.Random.DefaultPrng = .init(1471);
    const r = prng.random();
    try checkRot(f32, vt.srot_k.?, r);
    try checkRot(f64, vt.drot_k.?, r);
}

test "arm64's rot kernels at stride 2 have their stride-3 bits" {
    if (sysinfo.target.cpu.arch != .aarch64) return error.SkipZigTest;
    try check.eachCore(checkAll);
}

fn expectBits(comptime F: type, want: []const F, got: []const F) !void {
    for (want, got) |w, g| try std.testing.expectEqual(bits(F, w), bits(F, g));
}

/// `scal` over `n` strided elements against a call an element, the
/// one-element loop: the four-a-step loops keep its bits (#1471).
fn checkScal(comptime F: type, kern: anytype, r: std.Random) !void {
    const alphas = [_]F{ 1.5, -0.0, std.math.inf(F), std.math.nan(F) };
    for ([_]usize{ 0, 2, 3 }) |inc| for (sizes) |n| for (alphas) |alpha| for ([_]i64{ 0, 1 }) |flag| {
        var x: [cap]F = undefined;
        fill(F, r, &x);
        var y = x;
        _ = kern(@intCast(n), 0, 0, alpha, &x, @intCast(inc), &x, 0, &x, @intCast(flag));
        for (0..n) |i| {
            const p = y[i * inc ..].ptr;
            _ = kern(1, 0, 0, alpha, p, @intCast(inc), p, 0, p, @intCast(flag));
        }
        try expectBits(F, &y, &x);
    };
}

/// `axpy` likewise, either stride past 1 or 0.
fn checkAxpy(comptime F: type, kern: anytype, r: std.Random) !void {
    const alpha: F = -1.25;
    for ([_][2]usize{ .{ 2, 2 }, .{ 1, 2 }, .{ 2, 1 }, .{ 3, 2 }, .{ 2, 0 }, .{ 0, 2 } }) |inc| for (sizes) |n| {
        var x: [cap]F = undefined;
        var y: [cap]F = undefined;
        fill(F, r, &x);
        fill(F, r, &y);
        var y1 = y;
        _ = kern(@intCast(n), 0, 0, alpha, &x, @intCast(inc[0]), &y, @intCast(inc[1]), &y, 0);
        for (0..n) |i| {
            const q = y1[i * inc[1] ..].ptr;
            _ = kern(1, 0, 0, alpha, x[i * inc[0] ..].ptr, @intCast(inc[0]), q, @intCast(inc[1]), q, 0);
        }
        try expectBits(F, &y1, &y);
    };
}

fn checkLoops(vt: *const Vtable) !void {
    var prng: std.Random.DefaultPrng = .init(1471);
    const r = prng.random();
    try checkScal(f32, vt.sscal_k.?, r);
    try checkScal(f64, vt.dscal_k.?, r);
    try checkAxpy(f32, vt.saxpy_k.?, r);
    // thunderx's `daxpy` is `daxpy_thunderx.c`'s block under the driver,
    // whose one element rounds apart from its loop
    const own = if (check.core) |c| !std.mem.eql(u8, @tagName(c), "thunderx") else true;
    if (own) try checkAxpy(f64, vt.daxpy_k.?, r);
}

test "arm64's strided scal and axpy keep a call an element's bits" {
    if (sysinfo.target.cpu.arch != .aarch64) return error.SkipZigTest;
    try check.eachCore(checkLoops);
}
