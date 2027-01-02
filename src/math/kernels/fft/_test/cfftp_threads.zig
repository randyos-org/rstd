//! Tests: the mixed radix transform through `io` (`Cfftp.execThrough`,
//! N175) gives `exec`'s bits at any chunk and worker count.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const cfftp = @import("../cfftp/__root__.zig");
const cmplx = @import("../cmplx.zig");
const plan_file = @import("../plan.zig");

const testing = std.testing;
const Complex = std.math.Complex;
const C = cmplx.C;

fn signal(comptime T: type, out: []C(T), seed: T) void {
    for (out, 0..) |*x, i| {
        const t: T = @floatFromInt(i);
        x.* = .{ .re = @sin(seed + 0.7 * t), .im = 0.5 * @cos(0.3 * t * t) };
    }
}

fn expectSameBits(a: anytype, b: anytype) !void {
    try testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b)));
}

test "mixed radix through io: exec's bits at any chunk and worker count" {
    const al = testing.allocator;
    // every fixed radix, rows and columns split, and one past 11 (passg)
    const sizes = [_]usize{ 2, 12, 64, 360, 1155, 9240, 5 * 13 * 16, 3 * 512 * 7 };
    inline for (.{ f32, f64 }) |T| for (sizes) |n| {
        var p = try cfftp.Cfftp(T).init(al, n);
        defer p.deinit(al);
        const buf = try al.alloc(C(T), 4 * n);
        defer al.free(buf);
        const x = buf[0..n];
        const want = buf[n .. 2 * n];
        const got = buf[2 * n .. 3 * n];
        const ch = buf[3 * n ..];
        signal(T, x, 2);
        for ([_]bool{ true, false }) |fwd| for ([_]T{ 1, 0.25 }) |f| {
            @memcpy(want, x);
            p.exec(want, ch, f, fwd);
            for ([_]usize{ 2, 3, 7, 64 }) |parts| for ([_]u32{ 1, 2, 4 }) |workers| {
                @memcpy(got, x);
                try p.execThrough(testing.io, parts, workers, got, ch, f, fwd);
                try expectSameBits(want, got);
            };
        };
    };
}

test "Plan from packInsideMin: a batch of one has the serial transform's bits" {
    const al = testing.allocator;
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        // past the minimum, with a factor 7 so pffft does not take it
        const n = 7 * std.math.ceilPowerOfTwoAssert(usize, plan_file.packInsideMin(T));
        var p = try fft.Plan(T).init(al, n);
        defer p.deinit(al);
        try testing.expect(p.kind == .pack);
        const scratch = try al.alloc(Complex(T), p.scratchLen());
        defer al.free(scratch);
        const x = try al.alloc(Complex(T), 2 * n);
        defer al.free(x);
        const got = x[0..n];
        const want = x[n..];
        for (got, 0..) |*v, i| {
            const t: T = @floatFromInt(i);
            v.* = .init(@sin(5 + 0.7 * t), 0.5 * @cos(0.3 * t * t));
        }
        @memcpy(want, got);
        try p.transform(testing.io, got, scratch, .forward, .{}, .ortho);
        p.exec(want, scratch[n..], plan_file.factor(T, n, true, .ortho), true);
        try expectSameBits(want, got);
    }
}
