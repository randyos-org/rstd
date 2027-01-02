//! Tests of `../bidiag_halves.zig` and `../Locked.zig`: divide and conquer's
//! halves at once give one worker's bits, and fail cleanly.

const std = @import("std");
const rstd = @import("rstd");
const blas = rstd.math.kernels.blas;
const guard = @import("../../blas/_test/guard.zig");
const test_io = @import("../../blas/_test/io.zig");
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const bidiag_svd = @import("../bidiag_svd.zig");
const lcheck = @import("check.zig");

const Io = std.Io;
const testing = std.testing;
const divideAndConquer = bidiag_svd.divideAndConquer;

/// A bidiagonal with entries over several magnitudes, and repeats.
fn fill(comptime F: type, diag: []F, sub: []F, seed: u64) void {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    for (diag, sub, 0..) |*d, *e, i| {
        d.* = (r.float(F) * 2 - 1) * std.math.pow(F, 10, @floatFromInt(@as(i32, @intCast(i % 5)) - 2));
        e.* = r.float(F) * 2 - 1;
        if (i % 7 == 3) d.* = diag[i - 1];
    }
}

/// One problem: `n`, the threshold, and whether `U` and `V` are wanted.
fn Case(comptime F: type) type {
    return struct {
        n: usize,
        threshold: usize,
        vectors: bool,

        /// Values, then `U` (or its two rows' storage) and `V`.
        fn len(c: @This()) usize {
            const rows: usize = if (c.vectors) c.n + 1 else 2;
            return c.n + rows * (c.n + 1) + if (c.vectors) c.n * c.n else 0;
        }

        /// On `want` workers (`blas.config`), scratch poisoned with NaN.
        fn run(c: @This(), io: Io, want: u32, out: []F) anyerror!void {
            const saved = blas.config.cpu_count;
            defer blas.config.cpu_count = saved;
            blas.config.cpu_count = want;
            const n = c.n;
            const d = out[0..n];
            const e = try testing.allocator.alloc(F, n);
            defer testing.allocator.free(e);
            fill(F, d, e, n * 31 + c.threshold);
            const rows: usize = if (c.vectors) n + 1 else 2;
            const u: ops.Mat(F) = .{ .ptr = out[n..].ptr, .rows = rows, .cols = n + 1, .ld = rows };
            u.fill(0);
            var poison: guard.Poison = .{ .child = testing.allocator };
            if (c.vectors) {
                const v: ops.Mat(F) = .{ .ptr = out[n + rows * (n + 1) ..].ptr, .rows = n, .cols = n, .ld = n };
                try divideAndConquer(poison.allocator(), io, F, d, e, .{ .full = u }, v, c.threshold);
            } else {
                try divideAndConquer(poison.allocator(), io, F, d, e, .{ .two_rows_storage = u }, null, c.threshold);
                // scratch, whatever it holds
                @memset(out[n..], 0);
            }
        }
    };
}

test "bidiag svd halves: one worker's bits at any worker count, with and without vectors" {
    _ = blas.coreName();
    inline for (.{ f64, f32 }) |F| {
        for ([_]usize{ 9, 40, 129, 300 }) |n| for ([_]usize{ 4, 25 }) |thr| for ([_]bool{ true, false }) |vectors| {
            if (check.rig() and n > 129) continue;
            const c: Case(F) = .{ .n = n, .threshold = thr, .vectors = vectors };
            lcheck.expectSameBits(F, c, Case(F).run, c.len(), "divide and conquer") catch |err| {
                check.say("n={d} threshold {d} vectors {}\n", .{ n, thr, vectors });
                return err;
            };
        };
    }
}

test "bidiag svd halves: an allocation failure in either half is OutOfMemory, with nothing leaked" {
    if (comptime !test_io.threaded_tests) return;
    _ = blas.coreName();
    const saved = blas.config.cpu_count;
    defer blas.config.cpu_count = saved;
    blas.config.cpu_count = 3;
    var th: test_io.TestIo = .init(testing.allocator, .{});
    defer th.deinit();
    const n = 120;
    var diag: [n]f64 = undefined;
    var sub: [n]f64 = undefined;
    const u = try ops.alloc(f64, testing.allocator, n + 1, n + 1);
    defer ops.free(f64, testing.allocator, u);
    const v = try ops.alloc(f64, testing.allocator, n, n);
    defer ops.free(f64, testing.allocator, v);
    var index: usize = 0;
    while (index < 300) : (index += 3) {
        fill(f64, &diag, &sub, 5);
        // the halves' allocations from the `index`th on fail; the root's
        // merge always does, past `Small`'s limit
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        var small: Small = .{ .child = failing.allocator(), .max = 64 * 1024 };
        try testing.expectError(error.OutOfMemory, divideAndConquer(small.allocator(), th.io(), f64, &diag, &sub, .{ .full = u }, v, 4));
    }
}

/// Refuses `max` bytes or more, so no scratch block forms and the halves
/// allocate from the child.
const Small = struct {
    child: std.mem.Allocator,
    max: usize,

    fn allocator(s: *Small) std.mem.Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const s: *Small = @ptrCast(@alignCast(ctx));
        return if (len >= s.max) null else s.child.rawAlloc(len, alignment, ret);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) bool {
        const s: *Small = @ptrCast(@alignCast(ctx));
        return new_len < s.max and s.child.rawResize(memory, alignment, new_len, ret);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
        const s: *Small = @ptrCast(@alignCast(ctx));
        return if (new_len >= s.max) null else s.child.rawRemap(memory, alignment, new_len, ret);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const s: *Small = @ptrCast(@alignCast(ctx));
        s.child.rawFree(memory, alignment, ret);
    }
};
