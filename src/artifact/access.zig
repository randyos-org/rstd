//! Access scopes: what a reader touches stays alive until the scope
//! closes. A port of the RAD Debugger's `Access`, `AccessPt`,
//! `access_touch`, `access_close` and `access_pt_is_expired`
//! (`src/base/base_thread_context.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The
//! reference's per-thread free lists are a list per scope here.

const std = @import("std");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;

/// Something touched: by how many open scopes, and when last; `AccessPt`.
pub const AccessPt = struct {
    refcount: Atomic(u32) = .init(0),
    /// Written and read under the owner's lock: not every target has 64-bit
    /// atomics.
    last_time_touched_us: u64 = 0,
    last_update_idx_touched: u64 = 0,

    /// Held by no scope, untouched for `time_us` and for `update_idxs`
    /// updates; `access_pt_is_expired`.
    pub fn isExpired(pt: *const AccessPt, now_us: u64, update_idx: u64, time_us: u64, update_idxs: u64) bool {
        return pt.refcount.load(.acquire) == 0 and
            pt.last_time_touched_us +| time_us <= now_us and
            pt.last_update_idx_touched +| update_idxs <= update_idx;
    }
};

/// A reader's scope; closing it lets go of what it touched and wakes
/// whoever waits on that.
pub const Access = struct {
    gpa: Allocator,
    touches: std.ArrayList(Touch) = .empty,

    const Touch = struct { pt: *AccessPt, cv: ?*Io.Condition };

    /// `access_open`.
    pub fn init(gpa: Allocator) Access {
        return .{ .gpa = gpa };
    }

    /// `access_touch`, under the lock of `pt`'s owner.
    pub fn touch(a: *Access, pt: *AccessPt, cv: ?*Io.Condition, now_us: u64, update_idx: u64) Allocator.Error!void {
        try a.touches.ensureUnusedCapacity(a.gpa, 1);
        _ = pt.refcount.fetchAdd(1, .acq_rel);
        pt.last_time_touched_us = now_us;
        pt.last_update_idx_touched = update_idx;
        a.touches.appendAssumeCapacity(.{ .pt = pt, .cv = cv });
    }

    /// `access_close`.
    pub fn close(a: *Access, io: Io) void {
        var i = a.touches.items.len;
        while (i > 0) {
            i -= 1;
            const t = a.touches.items[i];
            _ = t.pt.refcount.fetchSub(1, .acq_rel);
            if (t.cv) |cv| cv.broadcast(io);
        }
        a.touches.deinit(a.gpa);
        a.* = .{ .gpa = a.gpa };
    }
};
