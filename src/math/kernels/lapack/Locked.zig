//! An allocator whose calls take turns on a spin lock: the fallback that
//! concurrent tasks share, over an allocator that need not be thread safe
//! (`pair.zig`'s divide and conquer halves). The lock is held only for
//! the child's call, which waits on no task, so a waiter spins for one
//! allocation at most.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const Locked = @This();

child: Allocator,
mutex: std.atomic.Mutex = .unlocked,

pub fn init(child: Allocator) Locked {
    return .{ .child = child };
}

pub fn allocator(l: *Locked) Allocator {
    return .{ .ptr = l, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
}

fn lock(l: *Locked) void {
    while (!l.mutex.tryLock()) std.atomic.spinLoopHint();
}

fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret: usize) ?[*]u8 {
    const l: *Locked = @ptrCast(@alignCast(ctx));
    l.lock();
    defer l.mutex.unlock();
    return l.child.rawAlloc(len, alignment, ret);
}

fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret: usize) bool {
    const l: *Locked = @ptrCast(@alignCast(ctx));
    l.lock();
    defer l.mutex.unlock();
    return l.child.rawResize(memory, alignment, new_len, ret);
}

fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret: usize) ?[*]u8 {
    const l: *Locked = @ptrCast(@alignCast(ctx));
    l.lock();
    defer l.mutex.unlock();
    return l.child.rawRemap(memory, alignment, new_len, ret);
}

fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret: usize) void {
    const l: *Locked = @ptrCast(@alignCast(ctx));
    l.lock();
    defer l.mutex.unlock();
    l.child.rawFree(memory, alignment, ret);
}
