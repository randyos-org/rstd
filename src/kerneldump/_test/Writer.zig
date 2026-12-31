//! Writes a kernel dump of a machine made up: memory given by virtual
//! address, for which it makes the page tables, the kernel's modules and
//! processors. For the tests of what reads such dumps, since a real one is
//! had only by a crash.

const std = @import("std");
const bytes = @import("../../bytes.zig");
const format = @import("../format.zig");
const x64 = @import("../../arch/__root__.zig").x64;
const wincontext = x64.wincontext;
const RegBlock = x64.RegBlock;

const Allocator = std.mem.Allocator;
const Writer = @This();
const Page = [format.page_size]u8;
const page_size = format.page_size;

pub const Module = struct {
    base: u64,
    size: u32,
    path: []const u8,
    time_date_stamp: u32 = 0,
    checksum: u32 = 0,
};

pub const Processor = struct {
    /// A `CONTEXT`.
    context: []const u8,
    stack: bytes.Range,
};

/// The forms a dump is written in.
pub const Form = enum { runs, bitmap, ranges, ranges_full };

arena: Allocator,
levels: u3,
root: u64,
/// Physical memory by page.
pages: std.array_hash_map.Auto(u64, *Page) = .empty,
next_page: u64 = 0x101,
/// Where the kernel's own things go.
next_vaddr: u64 = own_vaddr,
/// What `machine` does not fill is the caller's to set.
header: format.Header,

/// Where the things that `machine` makes start.
pub const own_vaddr: u64 = 0xffff_f800_1000_0000;

/// Places in the structures made here; a real kernel has its own.
const prcb = struct {
    const number = 0x20;
    const current_thread = 0x8;
    const context = 0x40;
    const size = 0x100;
};
const thread = struct {
    const stack_limit = 0x30;
    const stack_base = 0x38;
    const process = 0x98;
    const size = 0x100;
};
const process_size = 0x80;

pub fn init(arena: Allocator, levels: u3) Allocator.Error!Writer {
    var w: Writer = .{ .arena = arena, .levels = levels, .root = 0, .header = undefined };
    // as Windows and its debuggers begin
    for (std.mem.bytesAsSlice([4]u8, std.mem.asBytes(&w.header))) |*word| word.* = format.signature.*;
    w.header.bug_check_code = 0;
    w.header.bug_check_parameters = @splat(0);
    w.header.exception = std.mem.zeroes(format.Exception);
    w.header.system_time = 0;
    w.header.system_up_time = 0;
    w.root = try w.newPage();
    w.header.signature = format.signature.*;
    w.header.valid_dump = format.valid64.*;
    w.header.machine_image_type = format.machine_x64;
    // a Windows 11, for a reader that knows the kernel's structs by its build
    w.header.major_version = 15;
    w.header.minor_version = 26100;
    // the low bits are the address space's number
    w.header.directory_table_base = w.root * page_size | 2;
    return w;
}

fn newPage(w: *Writer) Allocator.Error!u64 {
    const n = w.next_page;
    // holes, as a machine has
    w.next_page += if (n % 5 == 0) 3 else 1;
    const p = try w.arena.create(Page);
    p.* = @splat(0);
    try w.pages.put(w.arena, n, p);
    return n;
}

/// The entry that maps `vaddr` in the table of `level`, 1 for a page of
/// 4 KiB, with the tables above it made.
pub fn entry(w: *Writer, vaddr: u64, level: u3) Allocator.Error!*[8]u8 {
    var table = w.root;
    var l = w.levels;
    while (true) : (l -= 1) {
        const i: usize = @intCast((vaddr >> @intCast(12 + 9 * (@as(u32, l) - 1))) & 511);
        const e = w.pages.get(table).?[i * 8 ..][0..8];
        if (l == level) return e;
        if (std.mem.readInt(u64, e, .little) == 0) std.mem.writeInt(u64, e, try w.newPage() * page_size | 0x63, .little);
        table = std.mem.readInt(u64, e, .little) / page_size;
    }
}

/// Puts `data` at `vaddr`, mapping what is not mapped yet in pages of 4 KiB.
pub fn put(w: *Writer, vaddr: u64, data: []const u8) Allocator.Error!void {
    var done: usize = 0;
    while (done < data.len) {
        const at = vaddr + done;
        const e = try w.entry(at, 1);
        if (std.mem.readInt(u64, e, .little) == 0) std.mem.writeInt(u64, e, try w.newPage() * page_size | 0x63, .little);
        const off: usize = @intCast(at % page_size);
        const n = @min(data.len - done, page_size - off);
        @memcpy(w.pages.get(std.mem.readInt(u64, e, .little) / page_size).?[off..][0..n], data[done..][0..n]);
        done += n;
    }
}

fn putValue(w: *Writer, vaddr: u64, v: anytype) Allocator.Error!void {
    var raw: [@sizeOf(@TypeOf(v))]u8 = undefined;
    std.mem.writeInt(@TypeOf(v), &raw, v, .little);
    return w.put(vaddr, &raw);
}

/// Room of the kernel's own for `size` bytes, in pages apart from others.
fn room(w: *Writer, size: usize) u64 {
    const at = w.next_vaddr;
    w.next_vaddr += std.mem.alignForward(u64, size, page_size) + page_size;
    return at;
}

/// The kernel's table, its modules and its processors; the first processor
/// made the bug check.
pub fn machine(w: *Writer, modules: []const Module, processors: []const Processor) Allocator.Error!void {
    const head = w.room(16);
    var last = head;
    for (modules) |m| {
        const at = w.room(@sizeOf(format.ModuleEntry));
        const name = w.room(m.path.len * 2);
        const wide = bytes.utf8ToWinStrAlloc(w.arena, m.path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidUtf8 => &.{},
        };
        try w.put(name, std.mem.sliceAsBytes(wide));
        try w.put(at, std.mem.asBytes(&moduleEntry(m, name, @intCast(wide.len * 2))));
        try w.putValue(last, at);
        last = at;
    }
    try w.putValue(last, head);
    const table = w.room(format.debugger_data.end);
    const list = w.room(processors.len * 8);
    var raw = tableBytes(w.levels);
    std.mem.writeInt(u64, raw[format.debugger_data.ps_loaded_module_list..][0..8], head, .little);
    std.mem.writeInt(u64, raw[format.debugger_data.ki_processor_block..][0..8], list, .little);
    try w.put(table, &raw);
    for (processors, 0..) |p, i| {
        const block = w.room(prcb.size);
        const running = w.room(thread.size);
        const context = w.room(p.context.len);
        try w.putValue(list + i * 8, block);
        try w.put(block, &(@as([prcb.size]u8, @splat(0))));
        try w.putValue(block + prcb.number, @as(u16, @intCast(i)));
        try w.putValue(block + prcb.current_thread, running);
        try w.putValue(block + prcb.context, context);
        try w.putValue(running + thread.stack_limit, p.stack.min);
        try w.putValue(running + thread.stack_base, p.stack.max);
        try w.put(context, p.context);
    }
    w.header.ps_loaded_module_list = head;
    w.header.kd_debugger_data_block = table;
    w.header.number_processors = @intCast(processors.len);
    if (processors.len != 0) @memcpy(w.header.context_record[0..processors[0].context.len], processors[0].context);
}

fn moduleEntry(m: Module, name: u64, size: u16) format.ModuleEntry {
    var e = std.mem.zeroes(format.ModuleEntry);
    e.dll_base = m.base;
    e.size_of_image = m.size;
    e.checksum = m.checksum;
    e.time_date_stamp = m.time_date_stamp;
    e.full_dll_name = .{ .length = size, .maximum_length = size, .pad = 0, .buffer = name };
    return e;
}

fn tableBytes(levels: u3) [format.debugger_data.end]u8 {
    const d = format.debugger_data;
    var raw: [d.end]u8 = @splat(0);
    raw[d.tag..][0..4].* = format.debugger_data_tag.*;
    std.mem.writeInt(u32, raw[d.size..][0..4], raw.len, .little);
    std.mem.writeInt(u16, raw[d.flags..][0..2], @as(u16, levels) << 2, .little);
    for ([_]struct { usize, u16 }{
        .{ d.offset_prcb_current_thread, prcb.current_thread },
        .{ d.offset_prcb_number, prcb.number },
        .{ d.offset_prcb_context, prcb.context },
        .{ d.size_ethread, thread.size },
        .{ d.size_eprocess, process_size },
        .{ d.offset_kthread_apc_process, thread.process },
    }) |x| std.mem.writeInt(u16, raw[x[0]..][0..2], x[1], .little);
    std.mem.writeInt(u32, raw[d.offset_kthread_stack_limit..][0..4], thread.stack_limit, .little);
    std.mem.writeInt(u32, raw[d.offset_kthread_stack_base..][0..4], thread.stack_base, .little);
    return raw;
}

/// The file in one of the forms with physical memory.
pub fn finish(w: *Writer, form: Form) Allocator.Error![]u8 {
    var numbers = try w.arena.dupe(u64, w.pages.keys());
    std.mem.sort(u64, numbers, {}, std.sort.asc(u64));
    var found: std.ArrayList(format.Run) = .empty;
    for (numbers) |n| {
        if (found.items.len != 0) {
            const last = &found.items[found.items.len - 1];
            if (last.base_page + last.page_count == n) {
                last.page_count += 1;
                continue;
            }
        }
        try found.append(w.arena, .{ .base_page = n, .page_count = 1 });
    }
    var out: std.ArrayList(u8) = .empty;
    var h = w.header;
    h.dump_type = @backingInt(@as(format.Kind, switch (form) {
        .runs => .full,
        .bitmap => .bitmap_kernel,
        .ranges => .ranges_kernel,
        .ranges_full => .ranges_full,
    }));
    switch (form) {
        .runs => {
            // the header has room for few: the holes between are written too
            const last = found.items[found.items.len - 1];
            const base = numbers[0];
            h.physical_memory.run_count = 1;
            h.physical_memory.runs[0] = .{ .base_page = base, .page_count = last.base_page + last.page_count - base };
            h.physical_memory.page_count = h.physical_memory.runs[0].page_count;
            try out.appendSlice(w.arena, std.mem.asBytes(&h));
            const all = try w.arena.alloc(u64, @intCast(h.physical_memory.page_count));
            for (all, 0..) |*d, k| d.* = base + k;
            numbers = all;
        },
        .bitmap => {
            try out.appendSlice(w.arena, std.mem.asBytes(&h));
            const count = std.mem.alignForward(u64, numbers[numbers.len - 1] + 1, 64);
            const first = std.mem.alignForward(u64, out.items.len + @sizeOf(format.Bitmap) + count / 8, page_size);
            try out.appendSlice(w.arena, std.mem.asBytes(&format.Bitmap{ .signature = "SDMP".*, .valid_dump = "DUMP".*, .unknown = @splat(0), .first_page = first, .present_pages = numbers.len, .pages = count }));
            const at = out.items.len;
            try out.appendNTimes(w.arena, 0, @intCast(first - at));
            for (numbers) |n| out.items[@intCast(at + n / 8)] |= @as(u8, 1) << @intCast(n % 8);
        },
        .ranges, .ranges_full => {
            try out.appendSlice(w.arena, std.mem.asBytes(&h));
            const size = (found.items.len + 1) * @sizeOf(format.Run);
            const first = std.mem.alignForward(u64, out.items.len + @sizeOf(format.Ranges) + size, page_size);
            const meta = first - @sizeOf(format.Header) - 0x20;
            try out.appendSlice(w.arena, std.mem.asBytes(&format.Ranges{ .marker = 0x40, .signature = "RDMP".*, .valid_dump = "DUMP".*, .unknown = 0, .metadata_size = meta, .first_page = first, .range_count = @intCast(found.items.len), .unknown2 = 0, .page_count = numbers.len }));
            try out.appendSlice(w.arena, std.mem.sliceAsBytes(found.items));
            try out.appendNTimes(w.arena, 0, @intCast(first - out.items.len));
        },
    }
    for (numbers) |n| try out.appendSlice(w.arena, if (w.pages.get(n)) |p| p else &@as(Page, @splat(0xee)));
    std.mem.writeInt(u64, out.items[@offsetOf(format.Header, "required_dump_space")..][0..8], out.items.len, .little);
    return out.items;
}

/// A piece of memory by virtual address.
pub const Block = struct { vaddr: u64, data: []const u8 };

/// What a small dump is made of.
pub const Small = struct {
    context: []const u8,
    processor: u16 = 0,
    stack: Block,
    modules: []const Module = &.{},
    blocks: []const Block = &.{},
    /// Of the thread and the process that ran, `ETHREAD` and `EPROCESS`.
    thread: u64 = 0,
    process: u64 = 0,
};

/// A small dump, which has none of the memory put before.
pub fn finishSmall(w: *Writer, s: Small) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var h = w.header;
    h.dump_type = @backingInt(format.Kind.triage);
    h.number_processors = 1;
    h.kd_debugger_data_block = own_vaddr;
    try out.appendSlice(w.arena, std.mem.asBytes(&h));
    var t = std.mem.zeroes(format.Triage);
    try out.appendSlice(w.arena, std.mem.asBytes(&t));
    t.context_offset = try w.add(&out, s.context);
    var block: [prcb.size]u8 = @splat(0);
    std.mem.writeInt(u16, block[prcb.number..][0..2], s.processor, .little);
    std.mem.writeInt(u64, block[prcb.current_thread..][0..8], s.thread, .little);
    t.prcb_offset = try w.add(&out, &block);
    var running: [thread.size]u8 = @splat(0);
    std.mem.writeInt(u64, running[thread.stack_limit..][0..8], s.stack.vaddr, .little);
    std.mem.writeInt(u64, running[thread.stack_base..][0..8], s.stack.vaddr + s.stack.data.len, .little);
    std.mem.writeInt(u64, running[thread.process..][0..8], s.process, .little);
    t.thread_offset = try w.add(&out, &running);
    t.process_offset = try w.add(&out, &@as([process_size]u8, @splat(0x70)));
    t.call_stack_offset = try w.add(&out, s.stack.data);
    t.size_of_call_stack = @intCast(s.stack.data.len);
    t.top_of_stack = s.stack.vaddr;
    t.debugger_data_offset = try w.add(&out, &tableBytes(4));
    t.debugger_data_size = format.debugger_data.end;
    t.string_pool_offset = @intCast(out.items.len);
    const drivers = try w.arena.alloc(format.Driver, s.modules.len);
    for (drivers, s.modules) |*d, m| {
        const wide = bytes.utf8ToWinStrAlloc(w.arena, m.path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidUtf8 => &.{},
        };
        const name = try w.add(&out, std.mem.asBytes(&@as(u32, @intCast(wide.len))));
        try out.appendSlice(w.arena, std.mem.sliceAsBytes(wide));
        d.* = .{ .name_offset = name, .pad = 0, .entry = moduleEntry(m, 0, 0) };
    }
    t.string_pool_size = @as(u32, @intCast(out.items.len)) - t.string_pool_offset;
    t.driver_list_offset = try w.add(&out, std.mem.sliceAsBytes(drivers));
    t.driver_count = @intCast(drivers.len);
    const list = try w.arena.alloc(format.DataBlock, s.blocks.len);
    for (list, s.blocks) |*d, b| d.* = .{ .address = b.vaddr, .offset = try w.add(&out, b.data), .size = @intCast(b.data.len) };
    t.data_blocks_offset = try w.add(&out, std.mem.sliceAsBytes(list));
    t.data_blocks_count = @intCast(list.len);
    t.valid_offset = try w.add(&out, format.triage_end);
    t.size_of_dump = @intCast(out.items.len);
    t.exception_offset = @offsetOf(format.Header, "exception");
    t.triage_options = std.math.maxInt(u32);
    std.mem.writeInt(u64, out.items[@offsetOf(format.Header, "required_dump_space")..][0..8], out.items.len, .little);
    @memcpy(out.items[@sizeOf(format.Header)..][0..@sizeOf(format.Triage)], std.mem.asBytes(&t));
    return out.items;
}

/// Adds `data` at a multiple of eight; where it is.
fn add(w: *Writer, out: *std.ArrayList(u8), data: []const u8) Allocator.Error!u32 {
    try out.appendNTimes(w.arena, 0, std.mem.alignForward(usize, out.items.len, 8) - out.items.len);
    const at: u32 = @intCast(out.items.len);
    try out.appendSlice(w.arena, data);
    return at;
}

/// A `CONTEXT` with the registers that say where a processor was.
pub fn contextAt(rip: u64, rsp: u64) [wincontext.size]u8 {
    return contextOf(&.{ .rip = rip, .rsp = rsp });
}

/// A `CONTEXT` with the instruction pointer and the general registers of `r`.
pub fn contextOf(r: *const RegBlock) [wincontext.size]u8 {
    var c = std.mem.zeroes(wincontext.Layout);
    c.rip = r.rip;
    c.gpr = .{ r.rax, r.rcx, r.rdx, r.rbx, r.rsp, r.rbp, r.rsi, r.rdi, r.r8, r.r9, r.r10, r.r11, r.r12, r.r13, r.r14, r.r15 };
    var out: [wincontext.size]u8 = @splat(0);
    out[0..@sizeOf(wincontext.Layout)].* = std.mem.toBytes(c);
    return out;
}
