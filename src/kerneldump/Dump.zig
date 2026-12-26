//! A kernel dump read as a debugger needs it: the machine's memory by virtual
//! address, its processors with their registers, the kernel's modules and the
//! bug check. What the file says is checked against its size, and what the
//! memory says against what is there: a list ends where it no longer reads.

const std = @import("std");
const bytes = @import("../bytes.zig");
const arch_ = @import("../arch/__root__.zig");
const format = @import("format.zig");
const modules_ = @import("modules.zig");
const paging = @import("paging.zig");
const physical = @import("physical.zig");
const processors_ = @import("processors.zig");
const small = @import("small.zig");
const Space = @import("Space.zig");
const bugcheck = @import("bugcheck.zig");
const BugCheck = bugcheck.BugCheck;

const Allocator = std.mem.Allocator;
const Dump = @This();

/// The kernel or a driver, as a minidump's module; its path is as the kernel
/// has it, `\SystemRoot\system32\ntoskrnl.exe`.
pub const Module = @import("../minidump/Dump.zig").Module;
pub const Processor = processors_.Processor;

/// The file; the caller keeps it as long as the dump.
data: []const u8,
arena: std.heap.ArenaAllocator.State,
kind: format.Kind,
attributes: format.Attributes,
space: Space,
/// In the order they were loaded, the kernel first.
modules: []const Module,
/// At least one.
processors: []const Processor,
/// The processor that made the bug check, in `processors`.
stopped: usize,
bug_check: BugCheck,

pub const Error = error{
    /// The file does not start as a kernel dump does.
    NotAKernelDump,
    /// The header, or what a small dump has after it, runs past the end.
    TruncatedHeader,
    /// Of a 32-bit machine, or of one that is not x64.
    UnsupportedMachine,
    /// Of a kind that is not read, `DUMP_TYPE_SUMMARY` among them.
    UnsupportedKind,
    /// Its pages are encrypted.
    Encrypted,
} || physical.Error;

/// Whether `data` starts as a kernel dump of any machine does.
pub fn is(data: []const u8) bool {
    if (data.len < 8 or !std.mem.eql(u8, data[0..4], format.signature)) return false;
    return std.mem.eql(u8, data[4..8], format.valid64) or std.mem.eql(u8, data[4..8], format.valid32);
}

pub fn init(gpa: Allocator, data: []const u8) Error!Dump {
    if (!is(data)) return error.NotAKernelDump;
    if (!std.mem.eql(u8, data[4..8], format.valid64)) return error.UnsupportedMachine;
    const header = bytes.readAt(format.Header, data, 0) orelse return error.TruncatedHeader;
    if (header.machine_image_type != format.machine_x64) return error.UnsupportedMachine;
    if (header.attributes.encrypted_dump_data) return error.Encrypted;

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();
    const kind: format.Kind = @fromBackingInt(header.dump_type);
    var out: Dump = .{
        .data = data,
        .arena = undefined,
        .kind = kind,
        .attributes = header.attributes,
        .space = undefined,
        .modules = &.{},
        .processors = &.{},
        .stopped = 0,
        .bug_check = .{ .code = header.bug_check_code, .parameters = header.bug_check_parameters },
    };
    const pages = switch (kind) {
        .full => try physical.read(arena, data, &header, .runs),
        .bitmap_full, .bitmap_kernel, .automatic => try physical.read(arena, data, &header, .bitmap),
        .ranges_kernel, .ranges_kernel_and_user, .ranges_full => try physical.read(arena, data, &header, .ranges),
        .triage => {
            const s = try small.read(arena, data, &header) orelse return error.TruncatedHeader;
            const one = try arena.alloc(Processor, 1);
            one[0] = s.processor;
            out.space = s.space;
            out.modules = s.modules;
            out.processors = one;
            out.arena = arena_state.state;
            return out;
        },
        .summary, .header, _ => return error.UnsupportedKind,
    };
    out.space = .{ .data = data, .memory = .{ .tables = .{ .root = header.directory_table_base, .memory = pages, .data = data } } };
    const table = findTable(&out.space, header.kd_debugger_data_block);
    out.modules = try modules_.walk(arena, &out.space, header.ps_loaded_module_list);
    const crashed = try arena.dupe(u8, header.context_record[0..arch_.x64.wincontext.size]);
    const list = try processors_.read(arena, &out.space, if (table) |*t| t else null, header.number_processors, crashed);
    out.processors = list.items;
    out.stopped = list.stopped;
    out.arena = arena_state.state;
    return out;
}

/// The kernel's table at `at`, read with four levels of page tables, or with
/// five, which only the table says; the levels of `space` are then its.
fn findTable(space: *Space, at: u64) ?processors_.Table {
    const tables = &space.memory.tables;
    for ([_]u3{ 4, 5 }) |levels| {
        tables.levels = levels;
        var raw: [format.debugger_data.end]u8 = undefined;
        const t = processors_.Table.from(raw[0..@intCast(space.read(at, &raw))]) orelse continue;
        if (t.pagingLevels() == 5 or levels == 4) return t;
    }
    tables.levels = 4;
    return null;
}

pub fn deinit(d: *Dump, gpa: Allocator) void {
    d.arena.promote(gpa).deinit();
    d.* = undefined;
}

/// Whether the machine went on after it was written.
pub fn isLive(d: *const Dump) bool {
    return d.attributes.live_dump_generated_dump or d.bug_check.code == bugcheck.live_system_dump;
}

/// The registers of `p`.
pub fn registers(p: *const Processor) ?arch_.x64.RegBlock {
    var out: arch_.x64.RegBlock = .{};
    return if (arch_.x64.wincontext.read(&out, p.context)) out else null;
}
