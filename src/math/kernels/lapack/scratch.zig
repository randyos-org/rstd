//! A routine's scratch from one block, taken and given back in order
//! (`std.heap.BufferFirstAllocator`): for routines whose many blocks, each
//! freed on its own, cost more than their work at small sizes where the
//! allocator returns their pages as it frees them (macOS's medium blocks;
//! #900, #1130, #1125). Past the block, the caller's allocator serves.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// `f(al, args...)` with `al` over a block of `bytes` first, or `al`
/// alone when that block cannot be had.
pub fn call(al: Allocator, bytes: usize, comptime R: type, comptime f: anytype, args: anytype) R {
    const block = al.alignedAlloc(u8, .@"64", bytes) catch return @call(.auto, f, .{al} ++ args);
    defer al.free(block);
    var stack: std.heap.BufferFirstAllocator = .init(block, al);
    return @call(.auto, f, .{stack.allocator()} ++ args);
}
