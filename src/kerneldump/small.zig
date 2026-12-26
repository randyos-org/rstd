//! What a small kernel dump has after its header (`TRIAGE_DUMP64`): one
//! processor's registers and stack, the drivers by name, and memory in
//! blocks by virtual address, without the page tables.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const modules = @import("modules.zig");
const processors = @import("processors.zig");
const runs = @import("../minidump/runs.zig");
const wincontext = @import("../arch/__root__.zig").x64.wincontext;
const Module = @import("../minidump/Dump.zig").Module;
const Space = @import("Space.zig");

const Allocator = std.mem.Allocator;

pub const Small = struct {
    space: Space,
    modules: []const Module,
    processor: processors.Processor,
};

/// Null where the file ends before.
pub fn read(arena: Allocator, data: []const u8, header: *const format.Header) Allocator.Error!?Small {
    const t = bytes.readAt(format.Triage, data, @sizeOf(format.Header)) orelse return null;
    const table = processors.Table.from(bytes.clampedSlice(data, t.debugger_data_offset, @as(u64, t.debugger_data_offset) + t.debugger_data_size));
    var processor: processors.Processor = .{ .number = null, .context = contextOf(data, &t) orelse try arena.dupe(u8, header.context_record[0..wincontext.size]) };
    var blocks: std.ArrayList(runs.Memory) = .empty;
    try runs.add(arena, &blocks, data, t.top_of_stack, t.size_of_call_stack, t.call_stack_offset);
    try runs.add(arena, &blocks, data, t.data_page_address, t.data_page_size, t.data_page_offset);
    if (table != null and header.kd_debugger_data_block != format.unwritten)
        try runs.add(arena, &blocks, data, header.kd_debugger_data_block, t.debugger_data_size, t.debugger_data_offset);
    const room = (data.len -| t.data_blocks_offset) / @sizeOf(format.DataBlock);
    for (0..@intCast(@min(t.data_blocks_count, room))) |i| {
        const b = bytes.readAt(format.DataBlock, data, t.data_blocks_offset + i * @sizeOf(format.DataBlock)) orelse break;
        try runs.add(arena, &blocks, data, b.address, b.size, b.offset);
    }
    if (table) |k| try addObjects(arena, &blocks, data, &t, &k, &processor);
    const space: Space = .{ .data = data, .memory = .{ .blocks = runs.separate(blocks.items) } };
    if (table) |k| processor.stack = processors.stackOf(&space, &k, processor.thread);
    if (processor.stack.len() == 0 and t.size_of_call_stack != 0) {
        processor.stack = .{ .min = t.top_of_stack, .max = t.top_of_stack +| t.size_of_call_stack };
    }
    return .{ .space = space, .modules = try drivers(arena, data, &t, &space), .processor = processor };
}

fn contextOf(data: []const u8, t: *const format.Triage) ?[]const u8 {
    if (t.context_offset == 0) return null;
    const c = bytes.clampedSlice(data, t.context_offset, @as(u64, t.context_offset) + wincontext.size);
    return if (c.len == wincontext.size) c else null;
}

/// What the processor's block says, and the thread and the process it ran as
/// memory at their addresses, which the dump has in places of their own.
fn addObjects(arena: Allocator, blocks: *std.ArrayList(runs.Memory), data: []const u8, t: *const format.Triage, k: *const processors.Table, processor: *processors.Processor) Allocator.Error!void {
    const d = format.debugger_data;
    if (t.prcb_offset == 0) return;
    const number = k.get(u16, d.offset_prcb_number);
    if (number != 0) processor.number = if (bytes.readAt(u16, data, @as(u64, t.prcb_offset) + number)) |n| n else null;
    const current = k.get(u16, d.offset_prcb_current_thread);
    if (current == 0) return;
    processor.thread = bytes.readAt(u64, data, @as(u64, t.prcb_offset) + current) orelse return;
    if (processor.thread == 0 or t.thread_offset == 0) return;
    try runs.add(arena, blocks, data, processor.thread, k.get(u16, d.size_ethread), t.thread_offset);
    const process = k.get(u16, d.offset_kthread_apc_process);
    if (process == 0 or t.process_offset == 0) return;
    const at = bytes.readAt(u64, data, @as(u64, t.thread_offset) + process) orelse return;
    if (at != 0) try runs.add(arena, blocks, data, at, k.get(u16, d.size_eprocess), t.process_offset);
}

fn drivers(arena: Allocator, data: []const u8, t: *const format.Triage, space: *const Space) Allocator.Error![]const Module {
    var out: std.ArrayList(Module) = .empty;
    const room = (data.len -| t.driver_list_offset) / @sizeOf(format.Driver);
    for (0..@intCast(@min(t.driver_count, room))) |i| {
        const e = bytes.readAt(format.Driver, data, t.driver_list_offset + i * @sizeOf(format.Driver)) orelse break;
        if (e.entry.dll_base == 0) continue;
        const count = bytes.readAt(u32, data, e.name_offset) orelse 0;
        const from = @as(u64, e.name_offset) + 4;
        // no path of Windows's is longer
        const path = if (count > std.math.maxInt(i16)) "" else try Space.utf8(arena, bytes.clampedSlice(data, from, from + @as(u64, count) * 2));
        try out.append(arena, try modules.make(arena, space, &e.entry, path));
    }
    return out.items;
}
