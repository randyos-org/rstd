//! Times calls against each other: `race` grows each one's batch past the clock's cost, then takes the
//! fastest of several batches, the contestants' batches in turn (`blas_bench`'s sections).

const std = @import("std");
const Io = std.Io;

/// How a race is timed: each batch runs at least `min_ns`, and the fastest
/// of `batches` counts.
pub const Timing = struct {
    min_ns: i96,
    batches: usize,
};

/// One contestant: `run(ctx)` makes one call.
pub const Call = struct {
    ctx: *anyopaque,
    run: *const fn (*anyopaque) void,

    /// `ctx`'s call: its type's `run`.
    pub fn of(ctx: anytype) Call {
        return .{ .ctx = ctx, .run = @typeInfo(@TypeOf(ctx)).pointer.child.run };
    }
};

/// The most contestants one race takes.
pub const max_calls = 16;

/// A contestant takes no more batches once its batches have run this long in
/// all, so a call that collapsed (issue #1123) costs seconds, not hours.
pub const max_batch_ns: i96 = 5 * std.time.ns_per_s;

/// Seconds per call of each of `calls` into `out`, from each one's fastest
/// batch; the batches go round the contestants in turn, fewer past
/// `max_batch_ns`.
pub fn race(io: Io, t: Timing, calls: []const Call, out: []f64) error{TooManyCalls}!void {
    if (calls.len > max_calls or out.len < calls.len) return error.TooManyCalls;
    var reps: [max_calls]usize = undefined;
    var spent: [max_calls]i96 = undefined;
    for (calls, 0..) |c, i| {
        c.run(c.ctx); // warm up
        reps[i] = 1;
        var ns = batch(io, c, 1);
        while (ns < t.min_ns) : (ns = batch(io, c, reps[i])) reps[i] *= 2;
        // past the cap, the sizing batch is the only one
        spent[i] = ns;
        out[i] = if (ns >= max_batch_ns) perCall(ns, reps[i]) else std.math.inf(f64);
    }
    for (0..t.batches) |_| {
        for (calls, 0..) |c, i| {
            if (spent[i] >= max_batch_ns) continue;
            const ns = batch(io, c, reps[i]);
            spent[i] += ns;
            out[i] = @min(out[i], perCall(ns, reps[i]));
        }
    }
}

/// Seconds per call of a batch of `reps` calls that took `ns`.
fn perCall(ns: i96, reps: usize) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e9 / @as(f64, @floatFromInt(reps));
}

/// Nanoseconds for `reps` calls of `c`.
fn batch(io: Io, c: Call, reps: usize) i96 {
    const t0 = nanos(io);
    for (0..reps) |_| c.run(c.ctx);
    return nanos(io) - t0;
}

fn nanos(io: Io) i96 {
    return Io.Clock.awake.now(io).toNanoseconds();
}
