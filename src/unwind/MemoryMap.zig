//! Copies of a process's memory, each at its address, read as one address
//! space; what an unwinder reads. A port of the RAD Debugger's
//! `base/base_memory_map.h` and `.c` (`MemoryMap`, `memory_map_push`,
//! `memory_map_read`), commit d33d0a49 of EpicGames/raddebugger; MIT,
//! Copyright (c) Epic Games Tools. Its list is an array here, searched
//! newest first as the reference pushes to the front.

const MemoryMap = @This();

const std = @import("std");
const bytes = @import("../bytes.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

/// Bytes copied from `vaddr`.
pub const Chunk = struct {
    vaddr: u64,
    data: []const u8,

    fn range(c: Chunk) Range {
        return .{ .min = c.vaddr, .max = c.vaddr + c.data.len };
    }
};

chunks: std.ArrayList(Chunk) = .empty,
/// What the process has no memory at, not the reference's: a step that can do
/// without it does.
absent: std.ArrayList(Range) = .empty,

pub fn deinit(m: *MemoryMap, gpa: Allocator) void {
    m.chunks.deinit(gpa);
    m.absent.deinit(gpa);
}

/// Forgets every chunk; their bytes are the caller's.
pub fn clear(m: *MemoryMap) void {
    m.chunks.clearRetainingCapacity();
    m.absent.clearRetainingCapacity();
}

/// Adds `data`, the bytes at `vaddr`, kept by the caller while the map is
/// read; `memory_map_push`.
pub fn push(m: *MemoryMap, gpa: Allocator, vaddr: u64, data: []const u8) Allocator.Error!void {
    try m.chunks.append(gpa, .{ .vaddr = vaddr, .data = data });
}

/// Notes that `r` cannot be read; false where that was known.
pub fn markAbsent(m: *MemoryMap, gpa: Allocator, r: Range) Allocator.Error!bool {
    if (m.isAbsent(r.min)) return false;
    try m.absent.append(gpa, r);
    return true;
}

pub fn isAbsent(m: *const MemoryMap, vaddr: u64) bool {
    for (m.absent.items) |r| if (r.contains(vaddr)) return true;
    return false;
}

/// Whether a chunk covers exactly `r`.
pub fn has(m: *const MemoryMap, r: Range) bool {
    for (m.chunks.items) |c| {
        if (c.vaddr == r.min and c.vaddr + c.data.len == r.max) return true;
    }
    return false;
}

/// Copies the bytes at `vaddr` into `dst` as far as the chunks reach
/// without a gap; the count copied; `memory_map_read`.
pub fn read(m: *const MemoryMap, vaddr: u64, dst: []u8) u64 {
    const end = vaddr +| dst.len;
    var at = vaddr;
    while (at < end) {
        const start = at;
        var i = m.chunks.items.len;
        while (i > 0) {
            i -= 1;
            const c = m.chunks.items[i];
            if (!c.range().contains(at)) continue;
            const off: usize = @intCast(at - c.vaddr);
            const n: usize = @intCast(@min(end - at, c.data.len - off));
            @memcpy(dst[@intCast(at - vaddr)..][0..n], c.data[off..][0..n]);
            at += n;
            if (at >= end) break;
        }
        if (at == start) break;
    }
    return at - vaddr;
}

/// A little-endian `T` at `vaddr`, or null where not all of it is there;
/// `memory_map_read_struct`.
pub fn readInt(m: *const MemoryMap, comptime T: type, vaddr: u64) ?T {
    var buf: [@sizeOf(T)]u8 = undefined;
    if (m.read(vaddr, &buf) != buf.len) return null;
    return std.mem.readInt(T, &buf, .little);
}
