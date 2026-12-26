//! Runs of memory kept in a file, looked up by address: a minidump's by
//! virtual address, a kernel dump's by physical address too.

const std = @import("std");
const bytes = @import("../bytes.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

/// A run of memory and where its bytes are in the file.
pub const Memory = struct {
    vaddr: Range,
    foff: u64,
};

/// Adds the `size` bytes at `start`, cut off at the end of `data`.
pub fn add(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, start: u64, size: u64, foff: u64) Allocator.Error!void {
    const n = @min(size, data.len -| foff);
    if (n == 0) return;
    try out.append(arena, .{ .vaddr = .{ .min = start, .max = start +| n }, .foff = foff });
}

/// Sorts `memory` by address and cuts from each run what one before it has.
pub fn separate(memory: []Memory) []const Memory {
    std.mem.sort(Memory, memory, {}, struct {
        fn lessThan(_: void, a: Memory, b: Memory) bool {
            return a.vaddr.min < b.vaddr.min;
        }
    }.lessThan);
    var n: usize = 0;
    var end: u64 = 0;
    for (memory) |m| {
        const cut = end -| m.vaddr.min;
        if (cut >= m.vaddr.len()) continue;
        memory[n] = .{ .vaddr = .{ .min = m.vaddr.min + cut, .max = m.vaddr.max }, .foff = m.foff + cut };
        end = m.vaddr.max;
        n += 1;
    }
    return memory[0..n];
}

/// Reads `dst.len` bytes at `addr` of the file `data`, stopping at the first
/// byte that is in none of the runs; the count read.
pub fn read(memory: []const Memory, data: []const u8, addr: u64, dst: []u8) u64 {
    var done: usize = 0;
    var i = firstEndingAfter(memory, addr);
    while (done < dst.len and i < memory.len) : (i += 1) {
        const m = memory[i];
        const from = addr +% done;
        if (!m.vaddr.contains(from)) break;
        const n: usize = @intCast(@min(dst.len - done, m.vaddr.max - from));
        @memcpy(dst[done..][0..n], data[@intCast(m.foff + (from - m.vaddr.min))..][0..n]);
        done += n;
    }
    return done;
}

/// The first bytes at or past `addr` that are there in one piece, or their
/// part from there on; null past the last.
pub fn nextRange(memory: []const Memory, addr: u64) ?Range {
    const i = firstEndingAfter(memory, addr);
    if (i == memory.len) return null;
    const m = memory[i].vaddr;
    return .{ .min = @max(addr, m.min), .max = m.max };
}

fn firstEndingAfter(memory: []const Memory, addr: u64) usize {
    return std.sort.partitionPoint(Memory, memory, addr, struct {
        fn endsBefore(v: u64, m: Memory) bool {
            return m.vaddr.max <= v;
        }
    }.endsBefore);
}
