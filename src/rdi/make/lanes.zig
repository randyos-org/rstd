//! Running a bake stage's independent pieces on a few threads, in place
//! of the reference's lanes: each thread takes a contiguous range of the
//! pieces. Work that needs memory is done before, on one thread, so the
//! threads only fill what is laid out, and the result is the same for any
//! thread count.

const std = @import("std");
const sysinfo = @import("builtin");

/// Whether this target can start threads at all.
pub const can_spawn = !sysinfo.single_threaded and switch (sysinfo.target.os.tag) {
    .windows, .linux, .wasi => true,
    else => std.Thread.use_pthreads,
};

const max_threads = 64;

/// Calls `f(ctx, i)` for every `i` in `[0, count)`, on up to
/// `thread_count` threads, the calling one among them. A thread that
/// cannot be started has its range run on the calling thread.
pub fn forEach(thread_count: usize, count: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize) void) void {
    const Run = struct {
        fn range(c: @TypeOf(ctx), lo: usize, hi: usize) void {
            var i = lo;
            while (i < hi) : (i += 1) f(c, i);
        }
    };
    if (comptime !can_spawn) return Run.range(ctx, 0, count);
    const lanes = @max(@min(thread_count, count, max_threads), 1);
    if (lanes == 1) return Run.range(ctx, 0, count);
    var threads: [max_threads]?std.Thread = @splat(null);
    for (1..lanes) |lane| {
        const lo = lane * count / lanes;
        const hi = (lane + 1) * count / lanes;
        threads[lane] = std.Thread.spawn(.{}, Run.range, .{ ctx, lo, hi }) catch blk: {
            Run.range(ctx, lo, hi);
            break :blk null;
        };
    }
    Run.range(ctx, 0, count / lanes);
    for (threads[1..lanes]) |t| if (t) |thread| thread.join();
}
