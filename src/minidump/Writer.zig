//! A minidump of an x64 process made from what is known of it and its
//! memory as `source` reads it, on any host and of a process on any
//! machine: where Windows's `MiniDumpWriteDump` cannot be called, as for one
//! debugged through a connection. The threads' stacks, what they point to
//! and the modules' global variables are in it, or all its memory.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const arch_ = @import("../arch/__root__.zig");
const pe = @import("../pe/__root__.zig");
const ranges = @import("ranges.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;
const RegBlock = arch_.x64.RegBlock;
const wincontext = arch_.x64.wincontext;

pub const Source = struct {
    ctx: *anyopaque,
    /// `dst.len` bytes at `vaddr`, stopping at the first that does not read;
    /// the count read. An error where nothing will be read any more.
    read: *const fn (ctx: *anyopaque, vaddr: u64, dst: []u8) error{SourceGone}!u64,
    /// The first memory at or past `vaddr` that reads, or its part from
    /// there on; null past the last.
    nextReadable: *const fn (ctx: *anyopaque, vaddr: u64) ?Range,
};

pub const Thread = struct {
    id: u32,
    name: []const u8 = "",
    teb: u64 = 0,
    regs: RegBlock,
};

pub const Module = struct {
    range: Range,
    path: []const u8,
    /// The PDB its image names; none where the GUID is zero.
    pdb_name: []const u8 = "",
    pdb_guid: [16]u8 = @splat(0),
    pdb_age: u32 = 0,
};

pub const Exception = struct {
    thread_id: u32,
    code: u32,
    flags: u32 = 0,
    address: u64 = 0,
    parameters: []const u64 = &.{},
};

pub const Process = struct {
    id: u32,
    /// Seconds since 1970, for the header.
    time: u32 = 0,
    threads: []const Thread,
    modules: []const Module,
    exception: ?Exception = null,
};

pub const Error = error{
    /// What a small dump would have is past what 32 bits say; all the memory
    /// is not bound to that.
    MemoryTooLarge,
    /// What the memory is read from said so.
    SourceGone,
} || Allocator.Error || std.Io.Writer.Error;

/// `MINIDUMP_TYPE`: MiniDumpWithDataSegs and
/// MiniDumpWithIndirectlyReferencedMemory, or MiniDumpWithFullMemory.
const small_flags = 0x1 | 0x40;
const full_flags = 0x2;

/// Where Windows shows a process the system's version, and what is there.
const shared_data = 0x7ffe0000;
const shared_build = 0x260;
const shared_product = 0x264;
const shared_major = 0x26c;
const shared_minor = 0x270;

/// What of the memory a stack's words point to is kept, as Windows does.
const before = 256;
const after = 768;
/// More than any stack has.
const max_stack = 1 << 30;
/// More than any process has thread-local slots.
const max_tls = 1 << 16;
const chunk = 1 << 20;
const page = 4096;
/// The most memory a small dump has, all of it within a file offset's 32 bits.
const max_small = 0xc000_0000;

const Head = struct {
    a: Allocator,
    list: std.ArrayList(u8) = .empty,

    /// `v` at a place its type may be read from; where that is.
    fn put(h: *Head, v: anytype) Allocator.Error!u32 {
        return h.raw(std.mem.asBytes(&v));
    }

    fn raw(h: *Head, b: []const u8) Allocator.Error!u32 {
        try h.list.appendNTimes(h.a, 0, std.mem.alignForward(usize, h.list.items.len, 8) - h.list.items.len);
        const at: u32 = @intCast(h.list.items.len);
        try h.list.appendSlice(h.a, b);
        return at;
    }

    fn set(h: *Head, at: u32, v: anytype) void {
        @memcpy(h.list.items[at..][0..@sizeOf(@TypeOf(v))], std.mem.asBytes(&v));
    }

    /// `MINIDUMP_STRING`.
    fn string(h: *Head, s: []const u8) Allocator.Error!u32 {
        const wide = std.unicode.wtf8ToWtf16LeAllocZ(h.a, s) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidWtf8 => return h.string("?"),
        };
        const at = try h.put(@as(u32, @intCast(wide.len * 2)));
        try h.list.appendSlice(h.a, std.mem.sliceAsBytes(wide[0 .. wide.len + 1]));
        return at;
    }
};

/// Writes `p` to `w`, which is at the file's start; `gpa` for what is needed meanwhile.
/// Memory that no longer reads is written as zeros.
pub fn write(gpa: Allocator, w: *std.Io.Writer, source: Source, p: Process, full_memory: bool) Error!void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const readable = try ranges.readable(a, source);
    const memory = if (full_memory) readable else try wanted(a, source, p, readable);
    if (!full_memory and ranges.size(memory) > max_small) return error.MemoryTooLarge;
    var h: Head = .{ .a = a };
    var dirs: std.ArrayList(format.Directory) = .empty;
    _ = try h.put(std.mem.zeroes(format.Header));

    const system = try h.put(try systemInfo(source, try h.string("")));
    try dirs.append(a, directory(.system_info, system, @sizeOf(format.SystemInfo)));
    // MINIDUMP_MISC_INFO with the process's ID alone
    const misc = [6]u32{ 24, 1, p.id, 0, 0, 0 };
    try dirs.append(a, directory(.misc_info, try h.put(misc), 24));

    const contexts = try a.alloc(format.Location, p.threads.len);
    for (contexts, p.threads) |*c, *t| {
        var context: [wincontext.extended_size]u8 = undefined;
        wincontext.write(&context, &t.regs);
        c.* = .{ .foff = try h.raw(&context), .size = context.len };
    }
    const threads = try list(&h, p.threads.len, @sizeOf(format.Thread));
    try dirs.append(a, directory(.thread_list, threads, 4 + p.threads.len * @sizeOf(format.Thread)));
    try putNames(&h, &dirs, p.threads);
    try putModules(&h, &dirs, source, p.modules);
    if (p.exception) |e| try putException(&h, &dirs, p.threads, contexts, e);

    // the memory's list last, its bytes behind all else
    const kind: format.StreamKind = if (full_memory) .memory64_list else .memory_list;
    const head_size = std.mem.alignForward(usize, h.list.items.len, 8);
    const list_size = if (full_memory) 16 + memory.len * @sizeOf(format.MemoryDescriptor64) else 4 + memory.len * @sizeOf(format.MemoryDescriptor);
    try dirs.append(a, directory(kind, @intCast(head_size), list_size));
    const dirs_at = std.mem.alignForward(usize, head_size + list_size, 8);
    const start = dirs_at + dirs.items.len * @sizeOf(format.Directory);
    if (full_memory) {
        _ = try h.put([2]u64{ memory.len, start });
        for (memory) |r| _ = try h.put(format.MemoryDescriptor64{ .start = r.min, .size = r.len() });
    } else {
        _ = try h.put(@as(u32, @intCast(memory.len)));
        var at: u64 = start;
        for (memory) |r| {
            const d: format.MemoryDescriptor = .{ .start = r.min, .location = .{ .size = @intCast(r.len()), .foff = @intCast(at) } };
            try h.list.appendSlice(a, std.mem.asBytes(&d));
            at += r.len();
        }
    }
    for (p.threads, contexts, 0..) |*t, context, i| {
        const stack = try stackOf(source, t, readable);
        h.set(@intCast(threads + 4 + i * @sizeOf(format.Thread)), format.Thread{
            .id = t.id,
            .suspend_count = 0,
            .priority_class = 0,
            .priority = 0,
            .teb = t.teb,
            .stack = .{ .start = stack.min, .location = .{ .size = @intCast(stack.len()), .foff = placeOf(memory, start, stack.min) } },
            .context = context,
        });
    }
    _ = try h.raw(std.mem.sliceAsBytes(dirs.items));
    h.set(0, format.Header{
        .magic = format.magic,
        .version = 0xa793,
        .stream_count = @intCast(dirs.items.len),
        .directory_foff = @intCast(dirs_at),
        .checksum = 0,
        .time_date_stamp = p.time,
        .flags = if (full_memory) full_flags else small_flags,
    });
    std.debug.assert(h.list.items.len == start);
    try w.writeAll(h.list.items);

    const buf = try a.alloc(u8, chunk);
    for (memory) |r| {
        var at = r.min;
        while (at < r.max) {
            const part = buf[0..@intCast(@min(chunk, r.max - at))];
            const got = try source.read(source.ctx, at, part);
            // past what does not read there may be more
            const n: usize = @intCast(if (got != 0) got else @min(part.len, page - at % page));
            if (got == 0) @memset(part[0..n], 0);
            try w.writeAll(part[0..n]);
            at += n;
        }
    }
}

fn directory(kind: format.StreamKind, foff: u32, size: usize) format.Directory {
    return .{ .kind = @backingInt(kind), .location = .{ .size = @intCast(size), .foff = foff } };
}

/// A list's count, and place for as many entries of `size` bytes.
fn list(h: *Head, count: usize, size: usize) Allocator.Error!u32 {
    const at = try h.put(@as(u32, @intCast(count)));
    try h.list.appendNTimes(h.a, 0, count * size);
    return at;
}

/// Where `vaddr`'s byte is in the file; 0 where it is not in it, or past
/// what 32 bits say.
fn placeOf(memory: []const Range, start: usize, vaddr: u64) u32 {
    var at: u64 = start;
    for (memory) |r| {
        if (r.min <= vaddr and vaddr < r.max) return std.math.cast(u32, at + (vaddr - r.min)) orelse 0;
        at += r.len();
    }
    return 0;
}

fn systemInfo(source: Source, empty: u32) Error!format.SystemInfo {
    const major = try number(u32, source, shared_data + shared_major);
    return .{
        .arch = @backingInt(format.Arch.x64),
        .processor_level = 0,
        .processor_revision = 0,
        .processor_count = 1,
        .product_type = @truncate(try number(u32, source, shared_data + shared_product)),
        .major_version = major,
        .minor_version = try number(u32, source, shared_data + shared_minor),
        .build_number = try number(u32, source, shared_data + shared_build),
        // VER_PLATFORM_WIN32_NT
        .platform_id = 2,
        .csd_version_foff = empty,
        .suite_mask = 0,
        .pad = 0,
    };
}

fn number(comptime T: type, source: Source, vaddr: u64) Error!T {
    var b: [@sizeOf(T)]u8 = @splat(0);
    if (try source.read(source.ctx, vaddr, &b) != b.len) return 0;
    return std.mem.readInt(T, &b, .little);
}

/// The part of the stack in use.
fn stackOf(source: Source, t: *const Thread, readable: []const Range) Error!Range {
    const in = ranges.containing(readable, t.regs.rsp) orelse return .{};
    // `NT_TIB.StackBase`
    const base = try number(u64, source, t.teb +| 8);
    const end = if (t.teb != 0 and base > t.regs.rsp) @min(base, in.max) else in.max;
    return .{ .min = t.regs.rsp, .max = @min(end, t.regs.rsp +| max_stack) };
}

/// What a small dump has: the stacks, what they and the registers point to,
/// the threads' information blocks and the modules' variables, those of each
/// thread too.
fn wanted(a: Allocator, source: Source, p: Process, readable: []const Range) Error![]const Range {
    var out: std.ArrayList(Range) = .empty;
    for (p.threads) |*t| {
        const stack = try stackOf(source, t, readable);
        if (stack.len() != 0) try out.append(a, stack);
        if (t.teb != 0) try out.append(a, .{ .min = t.teb, .max = t.teb +| 0x1000 });
        const r = &t.regs;
        for ([_]u64{ r.rip, r.rax, r.rbx, r.rcx, r.rdx, r.rsi, r.rdi, r.rbp, r.r8, r.r9, r.r10, r.r11, r.r12, r.r13, r.r14, r.r15 }) |v| try around(a, &out, readable, v);
        const words = try a.alloc(u64, @intCast(@min(stack.len(), 1 << 20) / 8));
        const got: usize = @intCast(try source.read(source.ctx, stack.min, std.mem.sliceAsBytes(words)) / 8);
        for (words[0..got]) |v| try around(a, &out, readable, v);
    }
    var tls: std.ArrayList(Tls) = .empty;
    for (p.modules) |m| if (try headersOf(a, source, m.range)) |info| {
        if (try tlsOf(source, m, &info)) |t| try tls.append(a, t);
        for (info.sections) |s| {
            const start = m.range.min + s.virtual_address;
            if (s.flags.MEM_WRITE) try out.append(a, .{ .min = start, .max = @min(m.range.max, start + s.virtual_size) });
        }
    };
    for (p.threads) |*t| try addTls(a, &out, source, t, tls.items);
    return ranges.within(a, out.items, readable);
}

/// A module's thread-local variables: their slot and size.
const Tls = struct { index: u32, size: u64 };

fn tlsOf(source: Source, m: Module, info: *const pe.BinInfo) Error!?Tls {
    const dir = info.data_dir_vranges[@backingInt(pe.format.DataDirectoryIndex.tls)];
    if (dir.len() < @sizeOf(pe.format.TlsHeader64)) return null;
    var t: pe.format.TlsHeader64 = .{};
    if (try source.read(source.ctx, m.range.min +| dir.min, std.mem.asBytes(&t)) != @sizeOf(pe.format.TlsHeader64)) return null;
    const index = try number(u32, source, t.index_address);
    const size = (t.raw_data_end -| t.raw_data_start) +| t.zero_fill_size;
    return if (index < max_tls and size <= max_stack) .{ .index = index, .size = size } else null;
}

/// The thread's slots, and the modules' variables they point to.
fn addTls(a: Allocator, out: *std.ArrayList(Range), source: Source, t: *const Thread, modules: []const Tls) Error!void {
    if (t.teb == 0) return;
    // `TEB.ThreadLocalStoragePointer`
    const slots = try number(u64, source, t.teb +| 0x58);
    if (slots == 0) return;
    for (modules) |m| {
        const slot = slots +| m.index * 8;
        const block = try number(u64, source, slot);
        try out.append(a, .{ .min = slot, .max = slot +| 8 });
        if (block != 0) try out.append(a, .{ .min = block, .max = block +| m.size });
    }
}

fn around(a: Allocator, out: *std.ArrayList(Range), readable: []const Range, vaddr: u64) Allocator.Error!void {
    if (ranges.containing(readable, vaddr) == null) return;
    try out.append(a, .{ .min = vaddr -| before, .max = vaddr +| after });
}

fn putNames(h: *Head, dirs: *std.ArrayList(format.Directory), threads: []const Thread) Allocator.Error!void {
    var named: std.ArrayList(u8) = .empty;
    var count: u32 = 0;
    for (threads) |t| if (t.name.len != 0) {
        const at: u64 = try h.string(t.name);
        try named.appendSlice(h.a, std.mem.asBytes(&t.id));
        try named.appendSlice(h.a, std.mem.asBytes(&at));
        count += 1;
    };
    if (count == 0) return;
    const at = try h.put(count);
    try h.list.appendSlice(h.a, named.items);
    try dirs.append(h.a, directory(.thread_names, at, 4 + named.items.len));
}

fn putModules(h: *Head, dirs: *std.ArrayList(format.Directory), source: Source, modules: []const Module) Error!void {
    var out: std.ArrayList(u8) = .empty;
    for (modules) |m| {
        const info = try headersOf(h.a, source, m.range);
        var cv: format.Location = .{ .size = 0, .foff = 0 };
        if (!std.mem.allEqual(u8, &m.pdb_guid, 0)) {
            const head: pe.format.CvHeaderPdb70 = .{ .magic = pe.format.codeview_pdb70_magic, .guid = std.mem.bytesToValue(pe.format.Guid, &m.pdb_guid), .age = m.pdb_age };
            const record = try std.mem.concat(h.a, u8, &.{ std.mem.asBytes(&head), m.pdb_name, "\x00" });
            cv = .{ .foff = try h.raw(record), .size = @intCast(record.len) };
        }
        const entry: format.Module = .{
            .image_base = m.range.min,
            .image_size = std.math.lossyCast(u32, m.range.len()),
            .checksum = if (info) |i| i.check_sum else 0,
            .time_date_stamp = if (info) |i| i.timestamp else 0,
            .name_foff = try h.string(m.path),
            .version_info = std.mem.zeroes(format.FixedFileInfo),
            .cv_record = cv,
            .misc_record = .{ .size = 0, .foff = 0 },
            .pad = 0,
        };
        try out.appendSlice(h.a, std.mem.asBytes(&entry));
        try out.appendNTimes(h.a, 0, format.module_size - @sizeOf(format.Module));
    }
    const at = try h.put(@as(u32, @intCast(modules.len)));
    try h.list.appendSlice(h.a, out.items);
    try dirs.append(h.a, directory(.module_list, at, 4 + out.items.len));
}

fn putException(h: *Head, dirs: *std.ArrayList(format.Directory), threads: []const Thread, contexts: []const format.Location, e: Exception) Allocator.Error!void {
    var s = std.mem.zeroes(format.ExceptionStream);
    s.thread_id = e.thread_id;
    s.exception.code = e.code;
    s.exception.flags = e.flags;
    s.exception.address = e.address;
    const n = @min(e.parameters.len, format.max_exception_parameters);
    s.exception.parameter_count = @intCast(n);
    @memcpy(s.exception.parameters[0..n], e.parameters[0..n]);
    for (threads, contexts) |t, c| if (t.id == e.thread_id) {
        s.context = c;
    };
    try dirs.append(h.a, directory(.exception, try h.put(s), @sizeOf(format.ExceptionStream)));
}

/// The headers of the module at `range`, as they are in memory; null where
/// they do not read.
fn headersOf(a: Allocator, source: Source, range: Range) Error!?pe.BinInfo {
    // more than any linker's have
    const buf = try a.alloc(u8, @intCast(@min(range.len(), 4096)));
    const got: usize = @intCast(try source.read(source.ctx, range.min, buf));
    return pe.BinInfo.init(a, buf[0..got]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotPe, error.TruncatedHeader, error.UnknownOptionalHeader => null,
    };
}
