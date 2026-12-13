//! The allocator the static plans are built with at comptime
//! (`static_plan.zig`), in the place of an `Allocator`: each `alloc` is a
//! fresh comptime array and `free` does nothing; `freeze` copies a finished
//! table into a constant, which a global may hold.

const std = @import("std");

const ComptimeAllocator = @This();
const Alignment = std.mem.Alignment;

pub fn alloc(_: ComptimeAllocator, comptime T: type, comptime n: usize) error{OutOfMemory}![]T {
    comptime var a: [n]T = undefined;
    return &a;
}

pub fn alignedAlloc(_: ComptimeAllocator, comptime T: type, comptime alignment: Alignment, comptime n: usize) error{OutOfMemory}![]align(alignment.toByteUnits()) T {
    comptime var a: [n]T align(alignment.toByteUnits()) = undefined;
    return &a;
}

pub fn free(_: ComptimeAllocator, _: anytype) void {}

/// `s`, a table built with `alloc`, as a constant.
pub fn freeze(comptime T: type, comptime alignment: Alignment, comptime s: []align(alignment.toByteUnits()) const T) []align(alignment.toByteUnits()) const T {
    const c: [s.len]T align(alignment.toByteUnits()) = s[0..s.len].*;
    return &c;
}
