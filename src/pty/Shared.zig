//! A terminal's screen given to the host that writes into it itself
//! (`Host.server`), and the lock it is used with. The host writes into it
//! from a thread of its own and answers its programs from it; a view draws
//! it with the lock held. All that is pointed to stays where it is until the
//! `Pty` is closed.
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;

const Shared = @This();

io: std.Io,
/// Its allocator is one for several threads.
screen: *Screen,
lock: *std.Io.Mutex,
/// Told of what a view should draw again.
changed: ?*Changed = null,

/// Calls `func` when the screen has changed, or the last program has left:
/// once, until the view says by `take` that it is about to draw. The call
/// comes without the lock held, from the host's thread or from one that
/// calls `write`, `resize` or `hangUp`.
pub const Changed = struct {
    ctx: ?*anyopaque = null,
    func: *const fn (ctx: ?*anyopaque) void,
    told: std.atomic.Value(bool) = .init(false),

    pub fn tell(self: *Changed) void {
        if (!self.told.swap(true, .acq_rel)) self.func(self.ctx);
    }

    /// Before the lock is taken to draw: whether there was a change.
    pub fn take(self: *Changed) bool {
        return self.told.swap(false, .acq_rel);
    }
};

test "pty shared: told once until it is taken" {
    const Count = struct {
        fn add(ctx: ?*anyopaque) void {
            const n: *u32 = @ptrCast(@alignCast(ctx.?));
            n.* += 1;
        }
    };
    var n: u32 = 0;
    var c: Changed = .{ .ctx = &n, .func = Count.add };
    c.tell();
    c.tell();
    try std.testing.expectEqual(1, n);
    try std.testing.expect(c.take() and !c.take());
    c.tell();
    try std.testing.expectEqual(2, n);
}
