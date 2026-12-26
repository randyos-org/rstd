//! A caller-owned cache of scratch blocks for the `*With` forms of level 3
//! (issue #1481): each call takes its packing space from the cache, which
//! keeps what the call frees for the next and frees it all on `deinit`.
//! OpenBLAS keeps a buffer pool for the same reason (`blas_memory_alloc`).
//!
//! The plain routines take their scratch from the caller's allocator per call.
//! On an allocator that returns blocks this large to the OS, every call
//! faults in fresh pages: `smp_allocator`, the Windows heap from 1 MiB, and
//! glibc past its mmap threshold (up to 32 MB). That costs f32 `trsm` 2 to 3
//! times its time at n = 80 to 256 on Zen 3 (issue #1032). Give the plain
//! calls a caching allocator, or repeated calls one cache.
//!
//! One cache per thread of the caller: a call's workers may draw on it, each
//! request under a spin lock, but calls from several threads would trade its
//! blocks. Nothing resizes in place.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const ScratchCache = @This();

child: Allocator,
mutex: std.atomic.Mutex = .unlocked,
/// Blocks out on loan and blocks kept, by their whole length; `ptr` null
/// for an empty slot.
out: [slots]Block = @splat(.{}),
free: [slots]Block = @splat(.{}),

/// More than one call has live at once (`threaded.zig`: the packing space
/// and the barriers).
pub const slots = 4;

const Block = struct {
    ptr: ?[*]u8 = null,
    len: usize = 0,
    alignment: Alignment = .@"1",
};

/// A cache over `child`, which must outlive it.
pub fn init(child: Allocator) ScratchCache {
    return .{ .child = child };
}

/// Frees what is kept; everything lent must be back.
pub fn deinit(k: *ScratchCache) void {
    for (&k.free) |*b| if (b.ptr) |p| {
        k.child.rawFree(p[0..b.len], b.alignment, @returnAddress());
        b.* = .{};
    };
    for (k.out) |b| std.debug.assert(b.ptr == null);
}

/// The cache as an allocator: what the `*With` forms hand the plain ones.
pub fn allocator(k: *ScratchCache) Allocator {
    return .{ .ptr = k, .vtable = &.{ .alloc = alloc, .resize = Allocator.noResize, .remap = Allocator.noRemap, .free = release } };
}

/// The bytes it keeps between calls.
pub fn kept(k: *const ScratchCache) usize {
    var n: usize = 0;
    for (k.free) |b| n += b.len;
    return n;
}

fn lock(k: *ScratchCache) void {
    while (!k.mutex.tryLock()) std.atomic.spinLoopHint();
}

fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret: usize) ?[*]u8 {
    const k: *ScratchCache = @ptrCast(@alignCast(ctx));
    k.lock();
    defer k.mutex.unlock();
    const spot = for (&k.out) |*o| {
        if (o.ptr == null) break o;
    } else return k.child.rawAlloc(len, alignment, ret);
    // the smallest kept block that holds it
    var best: ?*Block = null;
    for (&k.free) |*b| {
        if (b.ptr == null or b.len < len or b.alignment.compare(.lt, alignment)) continue;
        if (best == null or b.len < best.?.len) best = b;
    }
    if (best) |b| {
        spot.* = b.*;
        b.* = .{};
        return spot.ptr;
    }
    const p = k.child.rawAlloc(len, alignment, ret) orelse return null;
    spot.* = .{ .ptr = p, .len = len, .alignment = alignment };
    return p;
}

fn release(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret: usize) void {
    const k: *ScratchCache = @ptrCast(@alignCast(ctx));
    k.lock();
    defer k.mutex.unlock();
    const lent = for (&k.out) |*o| {
        if (o.ptr == memory.ptr) break o;
    } else return k.child.rawFree(memory, alignment, ret);
    const block = lent.*;
    lent.* = .{};
    // into an empty slot, else in place of the smallest if that is smaller
    var into: *Block = &k.free[0];
    for (&k.free) |*b| {
        if (b.ptr == null) {
            into = b;
            break;
        }
        if (b.len < into.len) into = b;
    }
    if (into.ptr) |p| {
        if (into.len >= block.len) return k.child.rawFree(block.ptr.?[0..block.len], block.alignment, ret);
        k.child.rawFree(p[0..into.len], into.alignment, ret);
    }
    into.* = block;
}
