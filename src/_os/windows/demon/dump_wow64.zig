//! What a small dump of a 32-bit program needs beside what Windows puts in
//! one: `MiniDumpWriteDump` in a 64-bit process takes the 64-bit thread
//! blocks along, but not the 32-bit ones nor the thread-local variables they
//! lead to. RSTD's own; the RAD Debugger writes no dump.

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const memory = @import("memory.zig");
const Entity = @import("entity.zig").Entity;

const coff = std.coff;
const debug = win32.system.diagnostics.debug;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;
const Range = demon.Range;

/// A TEB32, to the end of its page.
const teb_size = 0x1000;
/// The most of one thread's thread-local block of a module.
const max_block = 1 << 20;

/// The memory still to be asked for, handed out one range a call.
pub const Extra = struct {
    ranges: []const Range = &.{},
    next: usize = 0,

    /// `ranges` is freed with `gpa`.
    pub fn init(gpa: Allocator, process: *Entity) Allocator.Error!Extra {
        var out: std.ArrayList(Range) = .empty;
        errdefer out.deinit(gpa);
        const p = process.handle orelse return .{};
        var threads = process.children();
        while (threads.nextEntity()) |t| {
            if (t.kind != .thread or t.arch != .x86 or t.thread_local_base == 0) continue;
            try out.append(gpa, .{ .min = t.thread_local_base, .max = t.thread_local_base + teb_size });
            const array = memory.readValue(u32, p, memory.tlsRootVaddr(.x86, t.thread_local_base)) orelse continue;
            if (array == 0) continue;
            var modules = process.children();
            while (modules.nextEntity()) |m| {
                if (m.kind != .module) continue;
                const size = tlsSize(p, m.vaddr_range.min);
                if (size == 0) continue;
                const slot = array + m.tls_index * 4;
                const block = memory.readValue(u32, p, slot) orelse continue;
                if (block == 0) continue;
                try out.append(gpa, .{ .min = slot, .max = slot + 4 });
                try out.append(gpa, .{ .min = block, .max = block + size });
            }
        }
        return .{ .ranges = try out.toOwnedSlice(gpa) };
    }

    pub fn deinit(x: *Extra, gpa: Allocator) void {
        gpa.free(x.ranges);
        x.* = undefined;
    }

    pub fn callback(x: *Extra) debug.MINIDUMP_CALLBACK_INFORMATION {
        return .{ .CallbackRoutine = &called, .CallbackParam = x };
    }
};

fn called(param: ?*anyopaque, input: ?*debug.MINIDUMP_CALLBACK_INPUT, output: ?*debug.MINIDUMP_CALLBACK_OUTPUT) callconv(.winapi) i32 {
    const x: *Extra = @ptrCast(@alignCast(param orelse return 0));
    const in = input orelse return 0;
    const out = output orelse return 0;
    return switch (in.CallbackType) {
        // as if there were no callback: all of them
        @backingInt(debug.ModuleCallback),
        @backingInt(debug.ThreadCallback),
        @backingInt(debug.ThreadExCallback),
        @backingInt(debug.IncludeThreadCallback),
        @backingInt(debug.IncludeModuleCallback),
        => 1,
        @backingInt(debug.MemoryCallback) => more: {
            if (x.next == x.ranges.len) break :more 0;
            const r = x.ranges[x.next];
            x.next += 1;
            out.Anonymous.Anonymous1 = .{ .MemoryBase = r.min, .MemorySize = @intCast(r.len()) };
            break :more 1;
        },
        else => 0,
    };
}

/// The size of a thread's block of the 32-bit image at `base`; 0 where it
/// has none.
fn tlsSize(p: HANDLE, base: u64) u64 {
    const lfanew = memory.readValue(u32, p, base + coff.pe_pointer_offset) orelse return 0;
    const at = base + lfanew + 4 + @sizeOf(coff.Header);
    const optional = memory.readValue(coff.OptionalHeader.PE32, p, at) orelse return 0;
    const index: u64 = @backingInt(coff.IMAGE.DIRECTORY_ENTRY.TLS);
    if (optional.standard.magic != .PE32 or optional.number_of_rva_and_sizes <= index) return 0;
    const dir = memory.readValue(coff.ImageDataDirectory, p, at + @sizeOf(coff.OptionalHeader.PE32) + index * 8) orelse return 0;
    if (dir.size < @sizeOf(pe.format.TlsHeader32)) return 0;
    const h = memory.readValue(pe.format.TlsHeader32, p, base + dir.virtual_address) orelse return 0;
    return @min(@as(u64, h.raw_data_end -| h.raw_data_start) + h.zero_fill_size, max_block);
}
