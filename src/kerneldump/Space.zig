//! The memory of a kernel dump by virtual address.

const std = @import("std");
const bytes = @import("../bytes.zig");
const paging = @import("paging.zig");
const runs = @import("../minidump/runs.zig");

const Allocator = std.mem.Allocator;
const Space = @This();

pub const Memory = union(enum) {
    /// All that is mapped in the address space current at the bug check.
    tables: paging.Tables,
    /// What a small dump has.
    blocks: []const runs.Memory,
};

/// The file.
data: []const u8,
memory: Memory,

/// Reads `dst.len` bytes at `vaddr`, stopping at the first byte the dump
/// does not have; the count read.
pub fn read(s: *const Space, vaddr: u64, dst: []u8) u64 {
    return switch (s.memory) {
        .tables => |*t| paging.read(t, vaddr, dst),
        .blocks => |b| runs.read(b, s.data, vaddr, dst),
    };
}

/// The first bytes at or past `vaddr` that the dump has in one piece, or a
/// part of them; null past the last.
pub fn nextRange(s: *const Space, vaddr: u64) ?bytes.Range {
    return switch (s.memory) {
        .tables => |*t| paging.nextRange(t, vaddr),
        .blocks => |b| runs.nextRange(b, vaddr),
    };
}

/// The `T` at `vaddr`, null where the dump does not have all of it.
pub fn value(s: *const Space, comptime T: type, vaddr: u64) ?T {
    var raw: [@sizeOf(T)]u8 = undefined;
    return if (s.read(vaddr, &raw) == raw.len) bytes.readAt(T, &raw, 0) else null;
}

/// The UTF-16 text of `size` bytes at `vaddr` in UTF-8; empty where it is
/// not there or no text.
pub fn string(s: *const Space, arena: Allocator, vaddr: u64, size: u16) Allocator.Error![]const u8 {
    const raw = try arena.alloc(u8, size & ~@as(u16, 1));
    return if (s.read(vaddr, raw) == raw.len) utf8(arena, raw) else "";
}

/// `raw`, UTF-16, in UTF-8; empty where it is not UTF-16.
pub fn utf8(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    const wide = try arena.alloc(u16, raw.len / 2);
    bytes.arrayLEToNative(u16, wide, raw[0 .. wide.len * 2]);
    return bytes.winStrToUtf8Alloc(arena, wide) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => "",
    };
}
