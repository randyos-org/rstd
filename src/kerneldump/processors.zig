//! The processors of a kernel dump, each with the registers it had as the
//! bug check stopped it, found through the kernel's table
//! (`KDDEBUGGER_DATA64` in `wdbgexts.h`).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const wincontext = @import("../arch/__root__.zig").x64.wincontext;
const Space = @import("Space.zig");

const Allocator = std.mem.Allocator;

/// More than Windows runs on.
const max_processors = 2048;

pub const Processor = struct {
    /// Null for the one that made the bug check where the dump does not tell
    /// which it is.
    number: ?u32,
    /// Its `KPRCB`, 0 where that is not known.
    prcb: u64 = 0,
    /// The `KTHREAD` it ran, 0 where that is not known.
    thread: u64 = 0,
    /// That thread's stack, empty where it is not known.
    stack: bytes.Range = .{ .min = 0, .max = 0 },
    /// Its `CONTEXT`.
    context: []const u8,
};

/// The kernel's table, as much of it as is used.
pub const Table = struct {
    raw: [format.debugger_data.end]u8,

    /// The table whose first `bytes` are given, null where they are none's.
    /// A field that an older kernel's does not have is 0.
    pub fn from(data: []const u8) ?Table {
        const d = format.debugger_data;
        const size = bytes.readAt(u32, data, d.size) orelse return null;
        if (!std.mem.eql(u8, data[d.tag..][0..4], format.debugger_data_tag)) return null;
        var out: Table = .{ .raw = @splat(0) };
        const n = @min(size, data.len, out.raw.len);
        @memcpy(out.raw[0..n], data[0..n]);
        return out;
    }

    pub fn get(t: *const Table, comptime T: type, off: usize) T {
        return std.mem.readInt(T, t.raw[off..][0..@sizeOf(T)], .little);
    }

    /// 5 for 57-bit addresses.
    pub fn pagingLevels(t: *const Table) u4 {
        return @truncate(t.get(u16, format.debugger_data.flags) >> 2);
    }
};

pub const List = struct { items: []const Processor, stopped: usize };

/// Up to `count` processors, the one that made the bug check with the
/// registers `crashed`, the header's, among them.
pub fn read(arena: Allocator, space: *const Space, table: ?*const Table, count: u32, crashed: []const u8) Allocator.Error!List {
    var out: std.ArrayList(Processor) = .empty;
    if (table) |t| for (0..@min(count, max_processors)) |i| {
        const p = try one(arena, space, t, @intCast(i)) orelse continue;
        try out.append(arena, p);
    };
    const own = registersOf(crashed);
    const stopped = for (out.items, 0..) |*p, i| {
        const r = registersOf(p.context);
        if (r.rip == own.rip and r.rsp == own.rsp) break i;
    } else for (out.items, 0..) |*p, i| {
        if (p.stack.contains(own.rsp)) break i;
    } else blk: {
        try out.append(arena, .{ .number = null, .context = crashed });
        break :blk out.items.len - 1;
    };
    out.items[stopped].context = crashed;
    return .{ .items = out.items, .stopped = stopped };
}

fn one(arena: Allocator, space: *const Space, t: *const Table, number: u32) Allocator.Error!?Processor {
    const d = format.debugger_data;
    const blocks = t.get(u64, d.ki_processor_block);
    if (blocks == 0) return null;
    const prcb = space.value(u64, blocks +% @as(u64, number) * 8) orelse return null;
    if (prcb == 0) return null;
    const context = try arena.alloc(u8, wincontext.size);
    // a pointer since Windows 7, the registers themselves before
    const pointer = t.get(u16, d.offset_prcb_context);
    const at = if (pointer != 0) space.value(u64, prcb +% pointer) orelse 0 else 0;
    const inside = t.get(u16, d.offset_prcb_proc_state_context);
    if (at == 0 or space.read(at, context) != context.len) {
        if (inside == 0 or space.read(prcb +% inside, context) != context.len) return null;
    }
    var out: Processor = .{ .number = number, .prcb = prcb, .context = context };
    const current = t.get(u16, d.offset_prcb_current_thread);
    if (current != 0) out.thread = space.value(u64, prcb +% current) orelse 0;
    out.stack = stackOf(space, t, out.thread);
    return out;
}

/// The stack of the `KTHREAD` at `thread`, empty where it is not known.
pub fn stackOf(space: *const Space, t: *const Table, thread: u64) bytes.Range {
    const none: bytes.Range = .{ .min = 0, .max = 0 };
    const limit = t.get(u32, format.debugger_data.offset_kthread_stack_limit);
    const base = t.get(u32, format.debugger_data.offset_kthread_stack_base);
    if (thread == 0 or limit == 0 or base == 0) return none;
    const min = space.value(u64, thread +% limit) orelse return none;
    const max = space.value(u64, thread +% base) orelse return none;
    return if (min < max) .{ .min = min, .max = max } else none;
}

fn registersOf(context: []const u8) struct { rip: u64, rsp: u64 } {
    const c = bytes.readAt(wincontext.Layout, context, 0) orelse return .{ .rip = 0, .rsp = 0 };
    return .{ .rip = c.rip, .rsp = c.gpr[4] };
}
