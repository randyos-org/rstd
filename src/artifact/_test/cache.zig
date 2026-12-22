//! The artifact cache with a computation that counts its calls; waits are
//! on events and deadlines, never sleeps, and fail after `limit_ms`.

const std = @import("std");
const artifact = @import("../__root__.zig");

const testing = std.testing;
const Io = std.Io;
const Atomic = std.atomic.Value;
const Artifact = artifact.Artifact;
const Cache = artifact.Cache;
const Access = artifact.Access;

/// How long a test waits for a worker before it fails.
const limit_ms = 10_000;

fn within(ms: i64) Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } };
}

const Ctx = struct {
    io: Io,
    calls: Atomic(u32) = .init(0),
    destroys: Atomic(u32) = .init(0),
    worker: Atomic(std.Thread.Id) = .init(0),
    /// Holds the computation of `gated` at generation 1.
    gate: Io.Event = .unset,
    destroyed: Io.Event = .unset,
    canceled: Io.Event = .unset,
};

fn ctxOf(p: ?*anyopaque) *Ctx {
    // zwanzig-disable-next-line optional-unwrap -- every test passes its context
    return @ptrCast(@alignCast(p.?));
}

/// `gen * 100 + calls`; `gated` waits for the gate at generation 1, and
/// `endless` runs until canceled.
fn create(p: ?*anyopaque, key: []const u8, cancel: *const Atomic(bool), status: *artifact.Status, gen: *u64) Artifact {
    const ctx = ctxOf(p);
    const calls = ctx.calls.fetchAdd(1, .acq_rel) + 1;
    ctx.worker.store(std.Thread.getCurrentId(), .release);
    if (std.mem.eql(u8, key, "gated") and gen.* == 1) {
        ctx.gate.waitTimeout(ctx.io, within(limit_ms)) catch {};
    }
    if (std.mem.eql(u8, key, "endless")) {
        // a computation looks at its signal as it goes
        const end = Io.Timestamp.now(ctx.io, .awake).addDuration(.fromMilliseconds(limit_ms));
        while (!cancel.load(.acquire) and Io.Timestamp.now(ctx.io, .awake).compare(.lt, end)) {
            ctx.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
        if (cancel.load(.acquire)) ctx.canceled.set(ctx.io);
        status.* = .failed;
        return .{};
    }
    return .{ .u64 = .{ gen.* * 100 + calls, 0, 0, 0 } };
}

fn destroy(p: ?*anyopaque, a: Artifact) void {
    _ = a;
    const ctx = ctxOf(p);
    _ = ctx.destroys.fetchAdd(1, .acq_rel);
    ctx.destroyed.set(ctx.io);
}

fn params(ctx: *Ctx, gen: u64, wait: bool) artifact.Params {
    return .{ .create = create, .destroy = destroy, .ctx = ctx, .gen = gen, .flags = .{ .wait_for_fresh = wait } };
}

fn later(c: *Cache) u64 {
    return c.nowUs() + limit_ms * std.time.us_per_ms;
}

test "artifact: computed once per key and generation, on a worker" {
    const io = testing.io;
    var ctx: Ctx = .{ .io = io };
    const c = try Cache.init(testing.allocator, io, .{});
    defer c.deinit();

    var a: Access = .init(testing.allocator);
    const first = try c.get(&a, "k", params(&ctx, 0, true), later(c));
    a.close(io);
    try testing.expect(first.got and !first.stale);
    try testing.expectEqual(@as(u64, 1), first.artifact.u64[0]);
    try testing.expect(ctx.worker.load(.acquire) != std.Thread.getCurrentId());

    a = .init(testing.allocator);
    const again = try c.get(&a, "k", params(&ctx, 0, true), later(c));
    a.close(io);
    try testing.expect(again.got and !again.stale);
    try testing.expect(again.artifact.eql(first.artifact));
    try testing.expectEqual(@as(u32, 1), ctx.calls.load(.acquire));

    a = .init(testing.allocator);
    const other = try c.get(&a, "j", params(&ctx, 0, true), later(c));
    a.close(io);
    try testing.expectEqual(@as(u64, 2), other.artifact.u64[0]);
}

test "artifact: a read without time gives the stale value, and a new generation computes again" {
    const io = testing.io;
    var ctx: Ctx = .{ .io = io };
    const c = try Cache.init(testing.allocator, io, .{});
    defer c.deinit();

    var a: Access = .init(testing.allocator);
    const old = try c.get(&a, "gated", params(&ctx, 0, true), later(c));
    a.close(io);
    try testing.expectEqual(@as(u64, 1), old.artifact.u64[0]);

    // generation 1 is held at the gate: a read with no time left does not wait
    a = .init(testing.allocator);
    const stale = try c.get(&a, "gated", params(&ctx, 1, false), 0);
    a.close(io);
    try testing.expect(stale.got and stale.stale);
    try testing.expect(stale.artifact.eql(old.artifact));
    ctx.gate.set(io);

    a = .init(testing.allocator);
    const fresh = try c.get(&a, "gated", params(&ctx, 1, true), later(c));
    a.close(io);
    try testing.expect(fresh.got and !fresh.stale);
    try testing.expectEqual(@as(u64, 102), fresh.artifact.u64[0]);
    try testing.expectEqual(@as(u32, 2), ctx.calls.load(.acquire));
    // the old value went when the new one came
    try testing.expectEqual(@as(u32, 1), ctx.destroys.load(.acquire));
}

test "artifact: what nobody touches is evicted" {
    const io = testing.io;
    var ctx: Ctx = .{ .io = io };
    const c = try Cache.init(testing.allocator, io, .{});
    defer c.deinit();

    var p = params(&ctx, 0, true);
    p.evict_threshold_us = 0;
    var a: Access = .init(testing.allocator);
    const v = try c.get(&a, "k", p, later(c));
    try testing.expect(v.got);
    a.close(io);
    c.nextUpdate();
    c.nextUpdate();
    c.wake();
    try ctx.destroyed.waitTimeout(io, within(limit_ms));
    try testing.expectEqual(@as(u32, 1), ctx.destroys.load(.acquire));

    // asked for again, it is computed again
    a = .init(testing.allocator);
    const again = try c.get(&a, "k", p, later(c));
    a.close(io);
    try testing.expectEqual(@as(u64, 2), again.artifact.u64[0]);
}

test "artifact: a computation nobody wants any more is canceled" {
    const io = testing.io;
    var ctx: Ctx = .{ .io = io };
    const c = try Cache.init(testing.allocator, io, .{});
    defer c.deinit();

    var p = params(&ctx, 0, false);
    p.evict_threshold_us = 0;
    var a: Access = .init(testing.allocator);
    const none = try c.get(&a, "endless", p, 0);
    a.close(io);
    try testing.expect(!none.got);
    c.nextUpdate();
    c.nextUpdate();
    try ctx.canceled.waitTimeout(io, within(limit_ms));
}
