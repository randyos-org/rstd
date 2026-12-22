//! The artifact cache: a table per create function, read by `get`, filled
//! by worker threads (`work.zig`). A port of the RAD Debugger's
//! `ac_init` and `ac_artifact_from_key_` and their types
//! (`src/artifact_cache/artifact_cache.c`, `.h`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The
//! reference's read-write stripe locks are plain mutexes here.

const Cache = @This();

const std = @import("std");
const artifact = @import("__root__.zig");
const access_mod = @import("access.zig");
const work = @import("work.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Artifact = artifact.Artifact;
const Access = access_mod.Access;
const AccessPt = access_mod.AccessPt;

pub const Options = struct {
    /// Threads that compute artifacts.
    workers: usize = 2,
    /// Locks per table, each guarding a share of its slots.
    stripes: usize = 16,
};

/// An artifact's place in its table; `AC_Node`. Its plain fields are its
/// stripe's to guard.
pub const Node = struct {
    next: ?*Node = null,
    prev: ?*Node = null,
    key: []u8,
    last_requested_gen: u64 = 0,
    last_completed_gen: u64 = 0,
    val: Artifact = .{},
    access_pt: AccessPt = .{},
    working_count: Atomic(u32) = .init(0),
    completion_count: Atomic(u32) = .init(0),
    evict_threshold_us: u64 = 0,
    last_touched_request_gen: u64 = 0,
    cancelled: Atomic(bool) = .init(false),
    /// Asked for from within a computation, so kept until the requests of
    /// that round are done.
    other_nodes_depend_on_me: Atomic(bool) = .init(false),
};

pub const Slot = struct {
    first: ?*Node = null,
    last: ?*Node = null,

    pub fn find(s: *const Slot, key: []const u8) ?*Node {
        var n = s.first;
        while (n) |x| : (n = x.next) {
            if (std.mem.eql(u8, x.key, key)) return x;
        }
        return null;
    }

    pub fn append(s: *Slot, n: *Node) void {
        n.prev = s.last;
        n.next = null;
        if (s.last) |l| l.next = n else s.first = n;
        s.last = n;
    }

    pub fn remove(s: *Slot, n: *Node) void {
        if (n.prev) |p| p.next = n.next else s.first = n.next;
        if (n.next) |x| x.prev = n.prev else s.last = n.prev;
        n.next = null;
        n.prev = null;
    }
};

pub const Stripe = struct {
    mutex: Io.Mutex = .init,
    cv: Io.Condition = .init,
};

/// The artifacts of one create function; `AC_Cache`.
pub const Kind = struct {
    create: artifact.CreateFn,
    destroy: ?artifact.DestroyFn,
    ctx: ?*anyopaque,
    slots: []Slot,
    stripes: []Stripe,

    pub const At = struct { slot: *Slot, stripe: *Stripe };

    pub fn at(k: *Kind, key: []const u8) At {
        const i: usize = @intCast(std.hash.Wyhash.hash(0, key) % k.slots.len);
        return .{ .slot = &k.slots[i], .stripe = &k.stripes[i % k.stripes.len] };
    }
};

/// `AC_Request`.
pub const Request = struct {
    key: []u8,
    gen: u64,
    cancel: *Atomic(bool),
    kind: *Kind,
    wide: bool,
    high_priority: bool,
};

/// `AC_RequestBatch`.
pub const Batch = struct {
    wide: std.ArrayList(Request) = .empty,
    thin: std.ArrayList(Request) = .empty,
};

gpa: Allocator,
io: Io,
stripes_count: usize,
kinds_mutex: Io.Mutex = .init,
kinds: std.ArrayList(*Kind) = .empty,
/// Guards `request_gen` and `update_idx`; taken last, never holding
/// another.
ticks_mutex: Io.Mutex = .init,
/// Moves on each time the workers run out of requests.
request_gen: u64 = 0,
/// The reference's update tick: moved on by `nextUpdate`.
update_idx: u64 = 0,
/// Guards `batches` and `wide_busy`; `work_cv` wakes the workers.
batch_mutex: Io.Mutex = .init,
/// High priority first.
batches: [2]Batch = .{ .{}, .{} },
work_cv: Io.Condition = .init,
loop_again: Atomic(bool) = .init(false),
wide_busy: bool = false,
busy_workers: Atomic(u32) = .init(0),
shutdown: Atomic(bool) = .init(false),
workers: []std.Thread = &.{},
workers_running: usize = 0,
cancel_thread: ?std.Thread = null,
cancel_mutex: Io.Mutex = .init,
cancel_cv: Io.Condition = .init,

/// Set on worker threads while they compute; the reference's `ac_tctx`
/// and `is_async_thread`.
pub threadlocal var in_work: bool = false;

pub const InitError = Allocator.Error || std.Thread.SpawnError;

/// Starts the workers and the thread that cancels what nobody wants;
/// `ac_init`.
pub fn init(gpa: Allocator, io: Io, opts: Options) InitError!*Cache {
    const c = try gpa.create(Cache);
    c.* = .{ .gpa = gpa, .io = io, .stripes_count = @max(1, opts.stripes) };
    errdefer c.deinit();
    c.workers = try gpa.alloc(std.Thread, opts.workers);
    for (c.workers) |*w| {
        w.* = try std.Thread.spawn(.{}, work.workerMain, .{c});
        c.workers_running += 1;
    }
    c.cancel_thread = try std.Thread.spawn(.{}, work.cancelMain, .{c});
    return c;
}

/// Stops the threads, canceling what they compute, and frees every
/// artifact with its destroy function.
pub fn deinit(c: *Cache) void {
    const io = c.io;
    c.shutdown.store(true, .release);
    work.cancelAll(c);
    c.batch_mutex.lockUncancelable(io);
    c.work_cv.broadcast(io);
    c.batch_mutex.unlock(io);
    c.cancel_mutex.lockUncancelable(io);
    c.cancel_cv.broadcast(io);
    c.cancel_mutex.unlock(io);
    for (c.workers[0..c.workers_running]) |w| w.join();
    if (c.cancel_thread) |t| t.join();
    c.gpa.free(c.workers);
    for (&c.batches) |*b| {
        for (b.wide.items) |r| c.gpa.free(r.key);
        for (b.thin.items) |r| c.gpa.free(r.key);
        b.wide.deinit(c.gpa);
        b.thin.deinit(c.gpa);
    }
    for (c.kinds.items) |k| {
        for (k.slots) |*s| {
            while (s.first) |n| {
                s.remove(n);
                if (n.completion_count.load(.acquire) != 0) if (k.destroy) |d| d(k.ctx, n.val);
                c.gpa.free(n.key);
                c.gpa.destroy(n);
            }
        }
        c.gpa.free(k.slots);
        c.gpa.free(k.stripes);
        c.gpa.destroy(k);
    }
    c.kinds.deinit(c.gpa);
    c.gpa.destroy(c);
}

/// The cache's clock, for deadlines.
pub fn nowUs(c: *Cache) u64 {
    return @intCast(@max(0, Io.Timestamp.now(c.io, .awake).toMicroseconds()));
}

/// The interface's next frame: artifacts untouched for two of them and
/// for their time may go; the reference's update tick.
pub fn nextUpdate(c: *Cache) void {
    c.ticks_mutex.lockUncancelable(c.io);
    defer c.ticks_mutex.unlock(c.io);
    c.update_idx += 1;
}

pub const Ticks = struct { update_idx: u64, request_gen: u64 };

/// The update tick and the request generation.
pub fn ticks(c: *Cache) Ticks {
    c.ticks_mutex.lockUncancelable(c.io);
    defer c.ticks_mutex.unlock(c.io);
    return .{ .update_idx = c.update_idx, .request_gen = c.request_gen };
}

/// Has the workers look for artifacts to evict now, not at their next
/// second.
pub fn wake(c: *Cache) void {
    c.batch_mutex.lockUncancelable(c.io);
    defer c.batch_mutex.unlock(c.io);
    c.loop_again.store(true, .release);
    c.work_cv.broadcast(c.io);
}

fn kindOf(c: *Cache, params: artifact.Params) Allocator.Error!*Kind {
    c.kinds_mutex.lockUncancelable(c.io);
    defer c.kinds_mutex.unlock(c.io);
    for (c.kinds.items) |k| {
        if (k.create == params.create) return k;
    }
    try c.kinds.ensureUnusedCapacity(c.gpa, 1);
    const k = try c.gpa.create(Kind);
    errdefer c.gpa.destroy(k);
    const slots = try c.gpa.alloc(Slot, @max(256, params.slots_count));
    errdefer c.gpa.free(slots);
    @memset(slots, .{});
    const stripes = try c.gpa.alloc(Stripe, c.stripes_count);
    @memset(stripes, .{});
    k.* = .{ .create = params.create, .destroy = params.destroy, .ctx = params.ctx, .slots = slots, .stripes = stripes };
    c.kinds.appendAssumeCapacity(k);
    return k;
}

fn touch(c: *Cache, access: *Access, n: *Node, stripe: *Stripe) Allocator.Error!void {
    const t = c.ticks();
    try access.touch(&n.access_pt, &stripe.cv, c.nowUs(), t.update_idx);
    n.last_touched_request_gen = t.request_gen;
}

fn pushRequest(c: *Cache, kind: *Kind, key: []const u8, params: artifact.Params, n: *Node) Allocator.Error!void {
    const k = try c.gpa.dupe(u8, key);
    errdefer c.gpa.free(k);
    c.batch_mutex.lockUncancelable(c.io);
    defer c.batch_mutex.unlock(c.io);
    const b = &c.batches[if (params.flags.high_priority) 0 else 1];
    const list = if (params.flags.wide) &b.wide else &b.thin;
    try list.append(c.gpa, .{ .key = k, .gen = params.gen, .cancel = &n.cancelled, .kind = kind, .wide = params.flags.wide, .high_priority = params.flags.high_priority });
    c.loop_again.store(true, .release);
    c.work_cv.broadcast(c.io);
}

fn deadline(us: u64) Io.Timeout {
    return .{ .deadline = .{ .raw = .fromNanoseconds(@as(i96, us) * std.time.ns_per_us), .clock = .awake } };
}

/// The artifact of `key`, computed on a worker where it is missing or of
/// another generation. Waits until `deadline_us` (`nowUs`'s clock) for a
/// first value, or for a fresh one with `wait_for_fresh`, and not at all
/// on a worker; what it returns stays alive until `access` closes;
/// `ac_artifact_from_key_`.
pub fn get(c: *Cache, access: *Access, key: []const u8, params: artifact.Params, deadline_us: u64) Allocator.Error!artifact.Lookup {
    const kind = try c.kindOf(params);
    const at = kind.at(key);
    const on_worker = in_work;
    var out: artifact.Lookup = .{};
    var need_request = false;

    // the value at hand, and the task of computing it anew if it is stale
    {
        at.stripe.mutex.lockUncancelable(c.io);
        defer at.stripe.mutex.unlock(c.io);
        if (at.slot.find(key)) |n| {
            n.last_requested_gen = params.gen;
            const stale = n.last_completed_gen != params.gen;
            if (n.completion_count.load(.acquire) != 0 and (!stale or !params.flags.wait_for_fresh)) {
                try c.touch(access, n, at.stripe);
                out = .{ .artifact = n.val, .got = true, .stale = stale };
            }
            if (stale) {
                need_request = n.working_count.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null;
                if (on_worker) n.other_nodes_depend_on_me.store(true, .release);
            }
        }
    }
    if (out.got and !need_request) return out;

    at.stripe.mutex.lockUncancelable(c.io);
    defer at.stripe.mutex.unlock(c.io);
    while (true) {
        const now = c.nowUs();
        const out_of_time = now >= deadline_us;
        const n = at.slot.find(key) orelse blk: {
            const n = try c.gpa.create(Node);
            errdefer c.gpa.destroy(n);
            n.* = .{ .key = try c.gpa.dupe(u8, key), .evict_threshold_us = params.evict_threshold_us };
            n.working_count.store(1, .release);
            n.other_nodes_depend_on_me.store(on_worker, .release);
            at.slot.append(n);
            need_request = true;
            break :blk n;
        };
        n.access_pt.last_time_touched_us = now;
        n.access_pt.last_update_idx_touched = c.ticks().update_idx;
        if (need_request) {
            need_request = false;
            c.pushRequest(kind, key, params, n) catch |err| {
                // nobody computes it, so the next lookup may ask again
                _ = n.working_count.fetchSub(1, .acq_rel);
                return err;
            };
        }
        if (!out.got and n.completion_count.load(.acquire) != 0 and
            (n.last_completed_gen == params.gen or !params.flags.wait_for_fresh or out_of_time))
        {
            try c.touch(access, n, at.stripe);
            out = .{ .artifact = n.val, .got = true, .stale = n.last_completed_gen != params.gen };
        }
        if (out_of_time or out.got or on_worker) break;
        at.stripe.cv.waitTimeout(c.io, &at.stripe.mutex, deadline(deadline_us)) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => break,
        };
    }
    return out;
}

test {
    std.testing.refAllDecls(Cache);
}
