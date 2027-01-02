//! Tests: pffft's complex and real transforms through `io`
//! (`transformThrough`, N164, N174) give the serial transform's bits at
//! any chunk and worker count.

const std = @import("std");
const rstd = @import("rstd");
const bitwise = @import("../../blas/_test/bitwise.zig");
const fft = rstd.math.kernels.fft;
const pffft = @import("../pffft/__root__.zig");
const plan_file = @import("../plan.zig");
const real_plan_file = @import("../real_plan.zig");

const testing = std.testing;
const Complex = std.math.Complex;

fn signal(comptime T: type, out: []T, seed: T) void {
    for (out, 0..) |*x, i| {
        const t: T = @floatFromInt(i);
        x.* = @sin(seed + 0.7 * t) + 0.5 * @cos(0.3 * t * t);
    }
}

fn expectSameBits(comptime T: type, a: []const T, b: []const T) !void {
    try testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b)));
}

/// Every direction and order, out of place and in place, serial against
/// each chunk and worker count.
fn check(comptime T: type, s: *const pffft.SetupOf(T), n: usize) !void {
    const al = testing.allocator;
    const len = if (s.kind == .real) n else 2 * n;
    const buf = try al.alloc(T, 5 * len);
    defer al.free(buf);
    const x = buf[0..len];
    const want = buf[len .. 2 * len];
    const got = buf[2 * len .. 3 * len];
    const w = buf[3 * len .. 4 * len];
    const w2 = buf[4 * len ..];
    signal(T, x, 3);
    for ([_]bool{ true, false }) |forward| for ([_]bool{ true, false }) |ordered| {
        s.transform(x.ptr, want.ptr, w.ptr, forward, ordered);
        for ([_]usize{ 2, 3, 7, 64 }) |parts| for ([_]u32{ 1, 2, 4, 6, 12 }) |workers| {
            @memset(got, 0);
            try s.transformThrough(testing.io, parts, workers, x.ptr, got.ptr, w2.ptr, forward, ordered);
            try expectSameBits(T, want, got);
            @memcpy(got, x);
            try s.transformThrough(testing.io, parts, workers, got.ptr, got.ptr, w2.ptr, forward, ordered);
            try expectSameBits(T, want, got);
        };
    };
}

test "pffft through io: the serial bits at any chunk and worker count, f32 and f64, 4 and 8 lanes" {
    const al = testing.allocator;
    // radix 2, 3, 4 and 5 passes, rows and columns split; 64 is radix 8 at 8 lanes
    const sizes = [_]usize{ 64, 192, 320, 4800, 16384 };
    for (sizes) |n| for ([_]usize{ 4, 8 }) |lanes| {
        var s = try pffft.Setup.initLanes(al, n, .complex, lanes);
        defer s.deinit(al);
        try check(f32, &s, n);
    };
    for (sizes) |n| {
        var s = try pffft.SetupOf(f64).init(al, n, .complex);
        defer s.deinit(al);
        try check(f64, &s, n);
    }
}

test "pffft through io, real: the serial bits at any chunk and worker count, f32 and f64, 4 and 8 lanes" {
    const al = testing.allocator;
    // radix 2, 3, 4 and 5 passes (odd and even `ido`), rows and columns split
    const sizes = [_]usize{ 64, 96, 160, 960, 4800, 16384 };
    for (sizes) |n| for ([_]usize{ 4, 8 }) |lanes| {
        if (lanes == 8 and n % 128 != 0) continue;
        var s = try pffft.Setup.initLanes(al, n, .real, lanes);
        defer s.deinit(al);
        try check(f32, &s, n);
    };
    for (sizes) |n| {
        var s = try pffft.SetupOf(f64).init(al, n, .real);
        defer s.deinit(al);
        try check(f64, &s, n);
    }
}

test "RealPlan from insideMin: a batch of one has the serial transform's bits" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const al = testing.allocator;
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        const n = real_plan_file.insideMin(T);
        var p = try fft.RealPlan(T).init(al, n);
        defer p.deinit(al);
        try testing.expect(p.kind == .simd);
        const scratch = try al.alloc(T, p.scratchLen());
        defer al.free(scratch);
        const x = try al.alloc(T, 2 * n);
        defer al.free(x);
        signal(T, x[0..n], 5);
        @memcpy(x[n..], x[0..n]);
        const spec = try al.alloc(Complex(T), 2 * (n / 2 + 1));
        defer al.free(spec);
        const got = spec[0 .. n / 2 + 1];
        const want = spec[n / 2 + 1 ..];
        try p.forward(testing.io, got, x[0..n], scratch, .{}, .ortho);
        p.run(x[n..], scratch[n..], plan_file.factor(T, n, true, .ortho), true);
        // the serial run's halfcomplex order, as the batch stores it
        for (want, 0..) |*w, j| w.* = real_plan_file.halfValue(T, x[n..], j);
        try expectSameBits(T, std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(want)), std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(got)));
    }
}

test "Plan from insideMin: a batch of one has the serial transform's bits" {
    const al = testing.allocator;
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        const n = plan_file.insideMin(T);
        var p = try fft.Plan(T).init(al, n);
        defer p.deinit(al);
        try testing.expect(p.kind == .simd);
        const scratch = try al.alloc(Complex(T), p.scratchLen());
        defer al.free(scratch);
        const x = try al.alloc(Complex(T), 2 * n);
        defer al.free(x);
        const got = x[0..n];
        const want = x[n..];
        signal(T, std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(got)), 5);
        @memcpy(want, got);
        try p.transform(testing.io, got, scratch, .forward, .{}, .ortho);
        p.exec(want, scratch[n..], plan_file.factor(T, n, true, .ortho), true);
        try expectSameBits(T, std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(want)), std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(got)));
    }
}
