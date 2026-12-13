//! The QZ and multishift QR's scratch arenas: `std.heap.ArenaAllocator`
//! over a child that never grows in place. Std's arena (Zig 0.17.1, 0.18
//! dev) grows its node in place from past a failed reservation, leaving the
//! request's size unused and the allocation below it unfreeable (issue
//! #1052): on the rigs' heap, which grows in place, the complex QZ's arena
//! took 36 MB at n = 120 (#1051). A new node instead keeps its frees.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// An arena over `child.*`, which must outlive it.
pub fn init(child: *const Allocator) std.heap.ArenaAllocator {
    return .init(noGrowth(child));
}

/// `child.*` without in-place growth; shrinking and freeing pass through.
pub fn noGrowth(child: *const Allocator) Allocator {
    return .{ .ptr = @constCast(child), .vtable = &vtable };
}

const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

fn of(ctx: *anyopaque) *const Allocator {
    return @ptrCast(@alignCast(ctx));
}

fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
    return of(ctx).rawAlloc(len, alignment, ra);
}

fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
    return new_len <= memory.len and of(ctx).rawResize(memory, alignment, new_len, ra);
}

fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
    return if (new_len <= memory.len) of(ctx).rawRemap(memory, alignment, new_len, ra) else null;
}

fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
    of(ctx).rawFree(memory, alignment, ra);
}
