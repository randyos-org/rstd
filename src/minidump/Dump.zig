//! A minidump read as a debugger needs it: the process's threads with their
//! registers, its modules, its memory by address and the exception that
//! ended it. Ported from the reading half of the RAD Debugger's
//! `d_ctrl_thread__open_crash_dump` and `d_process_read`
//! (`dbg_engine/dbg_engine_ctrl.c`) at d33d0a49 (MIT; Epic Games Tools).
//! What the file says is checked against its size: an entry that runs past
//! the end is left out, memory is cut off there.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const arch_ = @import("../arch/__root__.zig");
const wow64 = @import("wow64.zig");
const debug_dir = @import("../pe/debug_dir.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;
const Dump = @This();

/// The file; the caller keeps it as long as the dump.
data: []const u8,
arena: std.heap.ArenaAllocator.State,
header: format.Header,
/// Null where the dump does not say.
system: ?format.SystemInfo,
threads: []const Thread,
modules: []const Module,
/// By address, none overlapping another.
memory: []const Memory,
exception: ?Exception,
/// Where the processor's XSAVE area has what differs between processors.
xstate: arch_.x64.wincontext.Offsets,

pub const Thread = struct {
    id: u32,
    /// The thread's description, empty where it has none.
    name: []const u8 = "",
    teb: u64,
    /// The part of the stack in use.
    stack: Range,
    /// The processor's `CONTEXT` as Windows wrote it.
    context: []const u8,
};

pub const Module = struct {
    /// Where it was loaded.
    range: Range,
    /// Its file's path on the machine that wrote the dump.
    path: []const u8,
    time_date_stamp: u32,
    checksum: u32,
    /// The PDB its image names.
    codeview: debug_dir.CodeView,
};

/// A run of the process's memory and where its bytes are in the file.
pub const Memory = struct {
    vaddr: Range,
    foff: u64,
};

pub const Exception = struct {
    thread_id: u32,
    code: u32,
    flags: u32,
    address: u64,
    parameter_count: u32,
    parameters: [format.max_exception_parameters]u64,
    /// The registers as the exception found them, where `Thread.context` may
    /// be those of the handler that wrote the dump.
    context: []const u8,

    pub fn params(e: *const Exception) []const u64 {
        return e.parameters[0..e.parameter_count];
    }
};

pub const Error = error{
    /// The file does not start as a minidump does.
    NotAMinidump,
    /// The header or the directory of streams runs past the end of the file.
    TruncatedHeader,
} || Allocator.Error;

pub fn init(gpa: Allocator, data: []const u8) Error!Dump {
    if ((bytes.readAt(u32, data, 0) orelse return error.NotAMinidump) != format.magic) return error.NotAMinidump;
    const header = bytes.readAt(format.Header, data, 0) orelse return error.TruncatedHeader;
    const dir_size = @as(u64, header.stream_count) * @sizeOf(format.Directory);
    if (header.directory_foff + dir_size > data.len) return error.TruncatedHeader;

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    var system: ?format.SystemInfo = null;
    var exception: ?Exception = null;
    var modules: []const Module = &.{};
    var threads: []Thread = &.{};
    var names: []const u8 = "";
    var memory: std.ArrayList(Memory) = .empty;
    var xstate: arch_.x64.wincontext.Offsets = .{};
    for (0..header.stream_count) |i| {
        const dir = bytes.readAt(format.Directory, data, header.directory_foff + i * @sizeOf(format.Directory)) orelse break;
        const stream = at(data, dir.location);
        switch (@as(format.StreamKind, @fromBackingInt(dir.kind))) {
            .system_info => system = bytes.readAt(format.SystemInfo, stream, 0),
            .thread_list => threads = try readThreads(arena, data, stream),
            .thread_names => names = stream,
            .module_list => modules = try readModules(arena, data, stream),
            .exception => exception = readException(data, stream),
            .misc_info => xstate = readXState(stream),
            .memory_list => try addMemory(arena, &memory, data, stream),
            .memory64_list => try addMemory64(arena, &memory, data, stream),
            else => {},
        }
    }
    try nameThreads(arena, threads, data, names);
    return .{
        .data = data,
        .arena = arena_state.state,
        .header = header,
        .system = system,
        .threads = threads,
        .modules = modules,
        .memory = separate(memory.items),
        .exception = exception,
        .xstate = xstate,
    };
}

pub fn deinit(d: *Dump, gpa: Allocator) void {
    d.arena.promote(gpa).deinit();
    d.* = undefined;
}

/// What the program's code is for: a 32-bit one's dump that a 64-bit program
/// wrote is of an x64 processor.
pub fn programArch(d: *const Dump) arch_.Arch {
    const a = d.arch();
    return if (a == .x64 and wow64.is(d)) .x86 else a;
}

/// The registers of `t`, by the program's code; for the thread an exception
/// stopped, those the exception found. Null where the dump has none.
pub fn threadRegisters(d: *const Dump, t: *const Thread) ?arch_.x64.RegBlock {
    var regs: ?arch_.x64.RegBlock = null;
    if (d.exception) |e| if (e.thread_id == t.id) {
        regs = d.registers(e.context);
    };
    const own = regs orelse d.registers(t.context) orelse return null;
    return if (d.arch() == .x64 and wow64.is(d)) wow64.registers(d, t.teb, &own) else own;
}

/// The information block that the program's own code has of `t`; 0 where the
/// dump does not say.
pub fn threadBlock(d: *const Dump, t: *const Thread) u64 {
    return if (d.arch() == .x64 and wow64.is(d)) wow64.threadBlock(d, t.teb) else t.teb;
}

/// The processor of the process.
pub fn arch(d: *const Dump) arch_.Arch {
    const s = d.system orelse return .null;
    return switch (@as(format.Arch, @fromBackingInt(s.arch))) {
        .x64 => .x64,
        .x86 => .x86,
        .arm64 => .arm64,
        .arm => .arm32,
        .ia64, .unknown, _ => .null,
    };
}

/// The registers in `context`, one of the dump's, of an x64 or x86
/// processor, the vector registers' upper halves too where it has them; null
/// where it is too short.
pub fn registers(d: *const Dump, context: []const u8) ?arch_.x64.RegBlock {
    var out: arch_.x64.RegBlock = .{};
    if (d.arch() == .x86) return if (arch_.x86.wincontext.read(&out, context)) out else null;
    if (!arch_.x64.wincontext.read(&out, context)) return null;
    _ = arch_.x64.wincontext.readExtended(&out, context, d.xstate);
    return out;
}

/// Reads `dst.len` bytes at `vaddr`, stopping at the first byte the dump
/// does not have; the count read.
pub fn read(d: *const Dump, vaddr: u64, dst: []u8) u64 {
    var done: usize = 0;
    var i = firstEndingAfter(d.memory, vaddr);
    while (done < dst.len and i < d.memory.len) : (i += 1) {
        const m = d.memory[i];
        const from = vaddr +% done;
        if (!m.vaddr.contains(from)) break;
        const n: usize = @intCast(@min(dst.len - done, m.vaddr.max - from));
        @memcpy(dst[done..][0..n], d.data[@intCast(m.foff + (from - m.vaddr.min))..][0..n]);
        done += n;
    }
    return done;
}

/// The first address past `vaddr` whose byte the dump has, or null.
pub fn nextReadable(d: *const Dump, vaddr: u64) ?u64 {
    const i = firstEndingAfter(d.memory, vaddr);
    return if (i < d.memory.len) @max(vaddr, d.memory[i].vaddr.min) else null;
}

/// The first bytes at or past `vaddr` that the dump has in one piece, or
/// their part from there on; null past the last.
pub fn nextRange(d: *const Dump, vaddr: u64) ?Range {
    const i = firstEndingAfter(d.memory, vaddr);
    if (i == d.memory.len) return null;
    const m = d.memory[i].vaddr;
    return .{ .min = @max(vaddr, m.min), .max = m.max };
}

/// The thread with the ID `id`.
pub fn threadById(d: *const Dump, id: u32) ?*const Thread {
    for (d.threads) |*t| if (t.id == id) return t;
    return null;
}

fn firstEndingAfter(memory: []const Memory, vaddr: u64) usize {
    return std.sort.partitionPoint(Memory, memory, vaddr, struct {
        fn endsBefore(v: u64, m: Memory) bool {
            return m.vaddr.max <= v;
        }
    }.endsBefore);
}

fn at(data: []const u8, loc: format.Location) []const u8 {
    return bytes.clampedSlice(data, loc.foff, @as(u64, loc.foff) + loc.size);
}

/// How many entries of `size` bytes a list has: a count of `Count` first,
/// cut off at the end of `stream`.
fn listCount(comptime Count: type, stream: []const u8, first: usize, size: usize) usize {
    const count = bytes.readAt(Count, stream, 0) orelse return 0;
    return @intCast(@min(count, (stream.len -| first) / size));
}

fn readThreads(arena: Allocator, data: []const u8, stream: []const u8) Allocator.Error![]Thread {
    var out: std.ArrayList(Thread) = .empty;
    for (0..listCount(u32, stream, 4, @sizeOf(format.Thread))) |i| {
        const t = bytes.readAt(format.Thread, stream, 4 + i * @sizeOf(format.Thread)) orelse break;
        try out.append(arena, .{
            .id = t.id,
            .teb = t.teb,
            .stack = .{ .min = t.stack.start, .max = t.stack.start +| t.stack.location.size },
            .context = at(data, t.context),
        });
    }
    return out.items;
}

fn nameThreads(arena: Allocator, threads: []Thread, data: []const u8, stream: []const u8) Allocator.Error!void {
    for (0..listCount(u32, stream, 4, format.thread_name_size)) |i| {
        const off = 4 + i * format.thread_name_size;
        const id = bytes.readAt(u32, stream, off) orelse break;
        const foff = bytes.readAt(u64, stream, off + 4) orelse break;
        for (threads) |*t| {
            if (t.id == id) t.name = try string(arena, data, foff);
        }
    }
}

fn readModules(arena: Allocator, data: []const u8, stream: []const u8) Allocator.Error![]const Module {
    var out: std.ArrayList(Module) = .empty;
    for (0..listCount(u32, stream, 4, format.module_size)) |i| {
        const m = bytes.readAt(format.Module, stream, 4 + i * format.module_size) orelse break;
        try out.append(arena, .{
            .range = .{ .min = m.image_base, .max = m.image_base +| m.image_size },
            .path = try string(arena, data, m.name_foff),
            .time_date_stamp = m.time_date_stamp,
            .checksum = m.checksum,
            .codeview = if (m.cv_record.size == 0) .{} else debug_dir.codeViewAt(at(data, m.cv_record), 0),
        });
    }
    return out.items;
}

fn readException(data: []const u8, stream: []const u8) ?Exception {
    const s = bytes.readAt(format.ExceptionStream, stream, 0) orelse return null;
    return .{
        .thread_id = s.thread_id,
        .code = s.exception.code,
        .flags = s.exception.flags,
        .address = s.exception.address,
        .parameter_count = @min(s.exception.parameter_count, format.max_exception_parameters),
        .parameters = s.exception.parameters,
        .context = at(data, s.context),
    };
}

/// The offsets the system that wrote the dump had, which older ones do not say.
fn readXState(stream: []const u8) arch_.x64.wincontext.Offsets {
    var out: arch_.x64.wincontext.Offsets = .{};
    if (stream.len < format.misc_xstate_features + format.xstate_feature_count * @sizeOf(format.XStateFeature)) return out;
    const Component = arch_.x64.XStateComponent;
    for ([_]struct { Component, *u32 }{ .{ .opmask, &out.opmask }, .{ .zmm_h, &out.zmm_h }, .{ .zmm, &out.zmm } }) |x| {
        const at_feature = format.misc_xstate_features + @as(usize, @backingInt(x[0])) * @sizeOf(format.XStateFeature);
        const f = bytes.readAt(format.XStateFeature, stream, at_feature) orelse continue;
        if (f.size != 0) x[1].* = f.offset;
    }
    return out;
}

fn addMemory(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, stream: []const u8) Allocator.Error!void {
    for (0..listCount(u32, stream, 4, @sizeOf(format.MemoryDescriptor))) |i| {
        const m = bytes.readAt(format.MemoryDescriptor, stream, 4 + i * @sizeOf(format.MemoryDescriptor)) orelse break;
        try addRun(arena, out, data, m.start, m.location.size, m.location.foff);
    }
}

fn addMemory64(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, stream: []const u8) Allocator.Error!void {
    var foff = bytes.readAt(u64, stream, 8) orelse return;
    for (0..listCount(u64, stream, 16, @sizeOf(format.MemoryDescriptor64))) |i| {
        const m = bytes.readAt(format.MemoryDescriptor64, stream, 16 + i * @sizeOf(format.MemoryDescriptor64)) orelse break;
        try addRun(arena, out, data, m.start, m.size, foff);
        foff +|= m.size;
    }
}

fn addRun(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, start: u64, size: u64, foff: u64) Allocator.Error!void {
    const n = @min(size, data.len -| foff);
    if (n == 0) return;
    try out.append(arena, .{ .vaddr = .{ .min = start, .max = start +| n }, .foff = foff });
}

/// Sorts `memory` by address and cuts from each run what one before it has.
fn separate(memory: []Memory) []const Memory {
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

/// The `MINIDUMP_STRING` at `foff` in UTF-8; empty where it is not UTF-16.
fn string(arena: Allocator, data: []const u8, foff: u64) Allocator.Error![]const u8 {
    const size = bytes.readAt(u32, data, foff) orelse return "";
    const raw = bytes.clampedSlice(data, foff + 4, foff + 4 + size);
    const wide = try arena.alloc(u16, raw.len / 2);
    bytes.arrayLEToNative(u16, wide, raw);
    return bytes.winStrToUtf8Alloc(arena, wide) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => "",
    };
}
