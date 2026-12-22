//! The artifact cache's threads: workers that evict what nobody touches
//! and compute what is asked for, and one that cancels computations nobody
//! wants any more. A port of the RAD Debugger's `ac_async_tick` and
//! `ac_cancel_thread_entry_point` (`src/artifact_cache/artifact_cache.c`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools. Where the reference's lanes share a tick, each worker here takes
//! the next request, high priority first; a wide request runs on one
//! worker at a time.

const std = @import("std");
const artifact = @import("__root__.zig");
const Cache = @import("Cache.zig");

const Io = std.Io;
const Artifact = artifact.Artifact;
const Status = artifact.Status;
const Kind = Cache.Kind;
const Node = Cache.Node;
const Request = Cache.Request;

/// A node is expired after this many updates untouched, besides its time;
/// the reference's default.
const update_idxs = 2;

fn after(ms: i64) Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } };
}

/// Waits for requests (or a second, for eviction), then works.
pub fn workerMain(c: *Cache) void {
    const io = c.io;
    while (true) {
        c.batch_mutex.lockUncancelable(io);
        if (!c.loop_again.load(.acquire) and !c.shutdown.load(.acquire)) {
            c.work_cv.waitTimeout(io, &c.batch_mutex, after(1000)) catch {};
        }
        c.loop_again.store(false, .release);
        c.batch_mutex.unlock(io);
        if (c.shutdown.load(.acquire)) return;
        tick(c);
    }
}

fn tick(c: *Cache) void {
    _ = c.busy_workers.fetchAdd(1, .acq_rel);
    defer _ = c.busy_workers.fetchSub(1, .acq_rel);
    Cache.in_work = true;
    defer Cache.in_work = false;

    evict(c);
    while (!c.shutdown.load(.acquire)) {
        const r = take(c) orelse break;
        run(c, r);
    }

    // the request generation moves on once all requests are done
    c.batch_mutex.lockUncancelable(c.io);
    defer c.batch_mutex.unlock(c.io);
    for (c.batches) |b| {
        if (b.wide.items.len != 0 or b.thin.items.len != 0) return;
    }
    if (c.wide_busy) return;
    c.ticks_mutex.lockUncancelable(c.io);
    defer c.ticks_mutex.unlock(c.io);
    c.request_gen += 1;
}

/// The next request, high priority first, wide before thin.
fn take(c: *Cache) ?Request {
    c.batch_mutex.lockUncancelable(c.io);
    defer c.batch_mutex.unlock(c.io);
    for (&c.batches) |*b| {
        if (!c.wide_busy and b.wide.items.len != 0) {
            c.wide_busy = true;
            return b.wide.orderedRemove(0);
        }
        if (b.thin.items.len != 0) return b.thin.orderedRemove(0);
    }
    return null;
}

fn run(c: *Cache, r: Request) void {
    var status: Status = .good;
    var gen = r.gen;
    const val = r.kind.create(r.kind.ctx, r.key, r.cancel, &status, &gen);
    if (r.wide) {
        c.batch_mutex.lockUncancelable(c.io);
        c.wide_busy = false;
        c.batch_mutex.unlock(c.io);
    }
    if (status == .need_retry) {
        if (!r.cancel.load(.acquire) and requeue(c, r)) return;
        // Canceled: the reference leaves the node working, never computed
        // again nor evicted; here it is done, as failed.
        status = .failed;
    }
    store(c, r, status, gen, val);
    c.gpa.free(r.key);
}

fn requeue(c: *Cache, r: Request) bool {
    c.batch_mutex.lockUncancelable(c.io);
    defer c.batch_mutex.unlock(c.io);
    const b = &c.batches[if (r.high_priority) 0 else 1];
    (if (r.wide) &b.wide else &b.thin).append(c.gpa, r) catch return false;
    c.loop_again.store(true, .release);
    c.work_cv.broadcast(c.io);
    return true;
}

/// Writes a computation's result into its node, once no reader holds the
/// value it replaces, and wakes whoever waits for it.
fn store(c: *Cache, r: Request, status: Status, gen: u64, val: Artifact) void {
    const io = c.io;
    const k = r.kind;
    const at = k.at(r.key);
    at.stripe.mutex.lockUncancelable(io);
    defer at.stripe.mutex.unlock(io);
    defer at.stripe.cv.broadcast(io);
    const good = status == .good;
    const n = at.slot.find(r.key) orelse {
        if (good) if (k.destroy) |d| d(k.ctx, val);
        return;
    };
    if (good and n.completion_count.load(.acquire) > 0 and !n.val.eql(val)) {
        if (k.destroy) |d| {
            while (!n.access_pt.isExpired(c.nowUs(), c.ticks().update_idx, 0, 0)) {
                at.stripe.cv.waitUncancelable(io, &at.stripe.mutex);
            }
            d(k.ctx, n.val);
            n.val = .{};
        }
    }
    if (good) n.val = val;
    n.last_completed_gen = gen;
    _ = n.working_count.fetchSub(1, .acq_rel);
    _ = n.completion_count.fetchAdd(1, .acq_rel);
}

/// Frees the artifacts untouched for their time and two updates, unless
/// being computed, or asked for by a computation of a round not yet done.
fn evict(c: *Cache) void {
    const io = c.io;
    c.kinds_mutex.lockUncancelable(io);
    defer c.kinds_mutex.unlock(io);
    const t = c.ticks();
    for (c.kinds.items) |k| {
        for (k.slots, 0..) |*slot, i| {
            const stripe = &k.stripes[i % k.stripes.len];
            stripe.mutex.lockUncancelable(io);
            defer stripe.mutex.unlock(io);
            const now = c.nowUs();
            var it = slot.first;
            while (it) |n| {
                it = n.next;
                if (!n.access_pt.isExpired(now, t.update_idx, n.evict_threshold_us, update_idxs)) continue;
                if (n.working_count.load(.acquire) != 0) continue;
                if (n.other_nodes_depend_on_me.load(.acquire) and t.request_gen <= n.last_touched_request_gen) continue;
                slot.remove(n);
                if (n.completion_count.load(.acquire) != 0) if (k.destroy) |d| d(k.ctx, n.val);
                c.gpa.free(n.key);
                c.gpa.destroy(n);
            }
        }
    }
}

/// Every 50 ms while workers work, cancels the computations of nodes
/// untouched for their time; `ac_cancel_thread_entry_point`.
pub fn cancelMain(c: *Cache) void {
    const io = c.io;
    c.cancel_mutex.lockUncancelable(io);
    defer c.cancel_mutex.unlock(io);
    while (!c.shutdown.load(.acquire)) {
        c.cancel_cv.waitTimeout(io, &c.cancel_mutex, after(50)) catch {};
        if (c.shutdown.load(.acquire)) break;
        if (c.busy_workers.load(.acquire) != 0) cancelStale(c, false);
    }
}

/// Marks canceled the nodes being computed that nobody wants, or all of
/// them.
fn cancelStale(c: *Cache, all: bool) void {
    const io = c.io;
    c.kinds_mutex.lockUncancelable(io);
    defer c.kinds_mutex.unlock(io);
    const update_idx = c.ticks().update_idx;
    for (c.kinds.items) |k| {
        for (k.slots, 0..) |*slot, i| {
            const stripe = &k.stripes[i % k.stripes.len];
            stripe.mutex.lockUncancelable(io);
            defer stripe.mutex.unlock(io);
            const now = c.nowUs();
            var it = slot.first;
            while (it) |n| : (it = n.next) {
                if (n.working_count.load(.acquire) == 0) continue;
                if (all or n.access_pt.isExpired(now, update_idx, n.evict_threshold_us, update_idxs)) n.cancelled.store(true, .release);
            }
        }
    }
}

/// Cancels every computation, for shutting down.
pub fn cancelAll(c: *Cache) void {
    cancelStale(c, true);
}
