//! The kernel and the drivers loaded: `PsLoadedModuleList` in a kernel
//! dump's memory, with the PDB that each image names in its headers there.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const debug_dir = @import("../pe/debug_dir.zig");
const pe_format = @import("../pe/format.zig");
const BinInfo = @import("../pe/BinInfo.zig");
const Module = @import("../minidump/Dump.zig").Module;
const Space = @import("Space.zig");

const Allocator = std.mem.Allocator;

/// More than any machine loads: a list that goes round ends here.
const max_modules = 4096;

/// The modules of the list at `head`, in its order, the kernel first.
pub fn walk(arena: Allocator, space: *const Space, head: u64) Allocator.Error![]const Module {
    var out: std.ArrayList(Module) = .empty;
    var at = space.value(u64, head) orelse return &.{};
    while (at != head and at != 0 and out.items.len < max_modules) {
        const e = space.value(format.ModuleEntry, at) orelse break;
        at = e.flink;
        if (e.dll_base == 0) continue;
        const full = try space.string(arena, e.full_dll_name.buffer, e.full_dll_name.length);
        const path = if (full.len != 0) full else try space.string(arena, e.base_dll_name.buffer, e.base_dll_name.length);
        try out.append(arena, try make(arena, space, &e, path));
    }
    return out.items;
}

/// The module of the list's entry `e`.
pub fn make(arena: Allocator, space: *const Space, e: *const format.ModuleEntry, path: []const u8) Allocator.Error!Module {
    return .{
        .range = .{ .min = e.dll_base, .max = e.dll_base +| e.size_of_image },
        .path = path,
        .time_date_stamp = e.time_date_stamp,
        .checksum = e.checksum,
        .codeview = try codeView(arena, space, e.dll_base),
    };
}

/// How many entries of a debug directory are looked at, and the longest
/// record with a PDB's path.
const max_entries = 16;
const max_record = 1024;

/// What the image at `base` names as its PDB; empty where the memory does
/// not have it.
fn codeView(arena: Allocator, space: *const Space, base: u64) Allocator.Error!debug_dir.CodeView {
    var headers: [format.page_size]u8 = undefined;
    const got: usize = @intCast(space.read(base, &headers));
    const info = BinInfo.init(arena, headers[0..got]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotPe, error.TruncatedHeader, error.UnknownOptionalHeader => return .{},
    };
    if (info.data_dir_vranges.len <= @backingInt(pe_format.DataDirectoryIndex.debug)) return .{};
    const dir = info.data_dir_vranges[@backingInt(pe_format.DataDirectoryIndex.debug)];
    const count = @min(dir.len() / @sizeOf(debug_dir.DebugDirectory), max_entries);
    for (0..@intCast(count)) |i| {
        const d = space.value(debug_dir.DebugDirectory, base +% dir.min +% i * @sizeOf(debug_dir.DebugDirectory)) orelse break;
        if (d.type != .CODEVIEW) continue;
        const raw = try arena.alloc(u8, @min(d.size_of_data, max_record));
        const n: usize = @intCast(space.read(base +% d.address_of_raw_data, raw));
        const cv = debug_dir.codeViewAt(raw[0..n], 0);
        if (cv.path.len != 0) return cv;
    }
    return .{};
}
