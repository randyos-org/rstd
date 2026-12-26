//! Running a conversion stage's pieces (one per unit, or per type) on the
//! maker's lanes, in place of the reference's: each piece writes only its
//! own outputs, which the stage joins in order after, so the result is
//! the same for any thread count.

const std = @import("std");
const lanes = @import("../../make/lanes.zig");

const Allocator = std.mem.Allocator;

/// Calls `f(ctx, i)` for every `i` in `[0, count)` on up to
/// `thread_count` threads; out of memory if any call was.
pub fn run(thread_count: usize, count: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize) Allocator.Error!void) Allocator.Error!void {
    const Wrap = struct {
        ctx: @TypeOf(ctx),
        failed: bool = false,

        fn each(w: *@This(), i: usize) void {
            if (@atomicLoad(bool, &w.failed, .monotonic)) return;
            f(w.ctx, i) catch @atomicStore(bool, &w.failed, true, .monotonic);
        }
    };
    var w: Wrap = .{ .ctx = ctx };
    lanes.forEach(thread_count, count, &w, Wrap.each);
    if (w.failed) return error.OutOfMemory;
}

/// The number of ranges `runRanges` splits `count` pieces into.
pub fn rangeCount(thread_count: usize, count: usize) usize {
    return @max(@min(thread_count, count), 1);
}

/// Calls `f(ctx, r, lo, hi)` for each of the `rangeCount` contiguous
/// ranges `r` of `[0, count)`, in place of the reference's lane ranges, so
/// that a range can reuse its scratch; out of memory if any call was.
pub fn runRanges(thread_count: usize, count: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize, usize, usize) Allocator.Error!void) Allocator.Error!void {
    const n = rangeCount(thread_count, count);
    const Wrap = struct {
        ctx: @TypeOf(ctx),
        n: usize,
        count: usize,

        fn each(w: @This(), r: usize) Allocator.Error!void {
            return f(w.ctx, r, r * w.count / w.n, (r + 1) * w.count / w.n);
        }
    };
    return run(thread_count, n, Wrap{ .ctx = ctx, .n = n, .count = count }, Wrap.each);
}
