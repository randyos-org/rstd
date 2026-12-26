//! A call that waits for the other end, with an end to the waiting.

const std = @import("std");

const Io = std.Io;

fn Returned(comptime f: anytype) type {
    return @typeInfo(@TypeOf(f)).@"fn".return_type orelse noreturn;
}

/// What `f` returns, called with `args` on a thread of `io`'s; its waiting is
/// canceled after `ms`, and it is waited for either way.
pub fn limited(io: Io, ms: u32, comptime f: anytype, args: anytype) (Io.ConcurrentError || error{TooLate})!Returned(f) {
    const Task = struct {
        fn run(task_io: Io, done: *Io.Event, a: @TypeOf(args)) Returned(f) {
            defer done.set(task_io);
            return @call(.auto, f, a);
        }
    };
    var done: Io.Event = .unset;
    var task = try io.concurrent(Task.run, .{ io, &done, args });
    done.waitTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } }) catch if (!done.isSet()) {
        const late = task.cancel(io);
        if (@typeInfo(Returned(f)) == .error_union) late catch {};
        return error.TooLate;
    };
    return task.await(io);
}
