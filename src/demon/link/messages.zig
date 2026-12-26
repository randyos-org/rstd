//! What the bodies of the link's frames hold: the types of `rstd.demon`,
//! field by field. A change here goes with `handshake.protocol`, to which
//! `_test/messages.zig` holds their bytes.

const std = @import("std");
const codec = @import("codec.zig");
const demon = @import("../__root__.zig");
const RegBlock = @import("../../arch/x64/__root__.zig").RegBlock;

const Allocator = std.mem.Allocator;
const Writer = codec.Writer;
const Reader = codec.Reader;
const Handle = demon.Handle;
const Event = demon.Event;

pub const Error = Allocator.Error || codec.Error;

/// A frame's kind.
pub const Kind = enum(u8) {
    /// Said by each end while it has nothing else to say.
    here = 0,

    // the debugger's requests, answered in order
    launch = 1,
    attach = 2,
    kill = 3,
    detach = 4,
    run = 5,
    read = 6,
    write = 7,
    next_readable = 8,
    read_regs = 9,
    write_regs = 10,
    module_tls_vaddr = 11,
    processes = 12,
    /// Not answered, and taken while a run is under way.
    halt = 13,

    // the stub's
    answer = 32,
    /// The answer is no, with the reason where there is one.
    refused = 33,
    /// What a program the stub started wrote.
    output = 34,
};

/// The most of a frame's body.
pub const max_body = 16 << 20;
/// The most memory of one read or write.
pub const max_memory = 256 << 10;
/// The most of an event's text that is sent.
pub const max_text = 1 << 20;
/// The requests that may wait for their turn.
pub const max_waiting = 256;

/// How a program is started on the stub's machine; `demon.LaunchParams`
/// without what is this machine's.
pub const Launch = struct {
    cmd_line: []const []const u8,
    path: []const u8 = "",
    env: []const []const u8 = &.{},
    inherit_env: bool = true,
    debug_subprocesses: bool = false,
    no_window: bool = false,
    new_console: bool = false,
    /// The file there it reads as its standard input; empty for its own.
    stdin_path: []const u8 = "",
    /// What it writes comes back as `output`.
    capture_output: bool = false,
};

/// An event's thread and its registers, sent with a run's answer.
pub const ThreadRegs = struct { thread: Handle, block: RegBlock };

fn putTexts(w: *Writer, list: []const []const u8) Allocator.Error!void {
    try w.int(u32, @intCast(list.len));
    for (list) |s| try w.text(s);
}

fn getTexts(r: *Reader, arena: Allocator) Error![]const []const u8 {
    const out = try arena.alloc([]const u8, try r.count(4));
    for (out) |*s| s.* = try r.text();
    return out;
}

pub fn putLaunch(w: *Writer, l: Launch) Allocator.Error!void {
    try putTexts(w, l.cmd_line);
    try w.text(l.path);
    try putTexts(w, l.env);
    try w.text(l.stdin_path);
    for ([_]bool{ l.inherit_env, l.debug_subprocesses, l.no_window, l.new_console, l.capture_output }) |b| try w.flag(b);
}

/// Its texts are within what `r` reads, its lists in `arena`.
pub fn getLaunch(r: *Reader, arena: Allocator) Error!Launch {
    return .{
        .cmd_line = try getTexts(r, arena),
        .path = try r.text(),
        .env = try getTexts(r, arena),
        .stdin_path = try r.text(),
        .inherit_env = try r.flag(),
        .debug_subprocesses = try r.flag(),
        .no_window = try r.flag(),
        .new_console = try r.flag(),
        .capture_output = try r.flag(),
    };
}

pub fn putRunCtrls(w: *Writer, c: demon.RunCtrls) Allocator.Error!void {
    try w.handle(c.priority_thread);
    try w.handle(c.single_step_thread);
    try w.int(u32, @intCast(c.run_entities.len));
    for (c.run_entities) |h| try w.handle(h);
    try w.int(u32, @intCast(c.traps.len));
    for (c.traps) |t| {
        try w.handle(t.process);
        try w.int(u64, t.vaddr);
        try w.int(u64, t.id);
        try w.int(u32, t.flags);
        try w.int(u32, t.size);
    }
    for ([_]bool{ c.ignore_previous_exception, c.run_entities_are_unfrozen, c.run_entities_are_processes, c.debug_strings_apart }) |b| try w.flag(b);
    try w.flag(c.time_limit_ms != null);
    try w.int(u64, c.time_limit_ms orelse 0);
}

pub fn getRunCtrls(r: *Reader, arena: Allocator) Error!demon.RunCtrls {
    var c: demon.RunCtrls = .{ .priority_thread = try r.handle(), .single_step_thread = try r.handle() };
    const entities = try arena.alloc(Handle, try r.count(8));
    for (entities) |*h| h.* = try r.handle();
    c.run_entities = entities;
    const traps = try arena.alloc(demon.Trap, try r.count(32));
    for (traps) |*t| t.* = .{ .process = try r.handle(), .vaddr = try r.int(u64), .id = try r.int(u64), .flags = try r.int(u32), .size = try r.int(u32) };
    c.traps = traps;
    c.ignore_previous_exception = try r.flag();
    c.run_entities_are_unfrozen = try r.flag();
    c.run_entities_are_processes = try r.flag();
    c.debug_strings_apart = try r.flag();
    const limited = try r.flag();
    const limit = try r.int(u64);
    c.time_limit_ms = if (limited) limit else null;
    return c;
}

pub fn putEvents(w: *Writer, events: []const Event) Allocator.Error!void {
    try w.int(u32, @intCast(events.len));
    for (events) |e| try putEvent(w, e);
}

/// The events, their texts within what `r` reads.
pub fn getEvents(r: *Reader, arena: Allocator) Error![]Event {
    const out = try arena.alloc(Event, try r.count(least_event));
    for (out) |*e| e.* = try getEvent(r, arena);
    return out;
}

const least_event = 5 + 3 * 8 + 4 * 8 + 4 + 2 * 4 + 1 + 4 * 8 + 1 + 1;

fn putEvent(w: *Writer, e: Event) Allocator.Error!void {
    for ([_]u8{ @backingInt(e.kind), @backingInt(e.error_kind), @backingInt(e.memory_kind), @backingInt(e.exception_kind), @backingInt(e.arch) }) |b| try w.int(u8, b);
    for ([_]Handle{ e.process, e.thread, e.module }) |h| try w.handle(h);
    for ([_]u64{ e.address, e.size, e.instruction_pointer, e.stack_pointer, e.user_data, e.tls_root_vaddr }) |v| try w.int(u64, v);
    try w.text(e.string[0..@min(e.string.len, max_text)]);
    try w.int(u32, e.code);
    try w.int(u32, e.flags);
    try w.flag(e.exception_repeated);
    for (e.exception_params) |v| try w.int(u64, v);
    try w.int(u8, e.exception_param_count);
    try w.flag(e.module_info != null);
    if (e.module_info) |mi| try putModuleInfo(w, mi);
}

fn getEvent(r: *Reader, arena: Allocator) Error!Event {
    var e: Event = .{
        .kind = try r.tag(demon.EventKind),
        .error_kind = try r.tag(demon.ErrorKind),
        .memory_kind = try r.tag(demon.MemoryEventKind),
        .exception_kind = try r.tag(demon.ExceptionKind),
        .arch = try r.tag(@TypeOf(@as(Event, .{}).arch)),
        .process = try r.handle(),
        .thread = try r.handle(),
        .module = try r.handle(),
        .address = try r.int(u64),
        .size = try r.int(u64),
        .instruction_pointer = try r.int(u64),
        .stack_pointer = try r.int(u64),
        .user_data = try r.int(u64),
        .tls_root_vaddr = try r.int(u64),
        .string = try r.text(),
        .code = try r.int(u32),
        .flags = try r.int(u32),
        .exception_repeated = try r.flag(),
    };
    for (&e.exception_params) |*v| v.* = try r.int(u64);
    e.exception_param_count = try r.int(u8);
    if (e.exception_param_count > e.exception_params.len) return error.BadMessage;
    if (try r.flag()) {
        const mi = try arena.create(demon.ModuleInfo);
        mi.* = try getModuleInfo(r);
        e.module_info = mi;
    }
    return e;
}

fn putRange(w: *Writer, x: demon.Range) Allocator.Error!void {
    try w.int(u64, x.min);
    try w.int(u64, x.max);
}

fn getRange(r: *Reader) codec.Error!demon.Range {
    return .{ .min = try r.int(u64), .max = try r.int(u64) };
}

fn putModuleInfo(w: *Writer, mi: *const demon.ModuleInfo) Allocator.Error!void {
    try w.int(u8, @backingInt(mi.arch));
    try w.int(u64, mi.vsize);
    try w.int(u64, mi.entry_point_voff);
    try w.text(mi.module_path);
    try w.text(mi.debug_info_path);
    try w.raw(&mi.debug_info_guid);
    for ([_]u64{ mi.debug_info_timestamp, mi.debug_info_age, mi.tls_index, mi.tls_offset, mi.raddbg_is_attached_marker_voff }) |v| try w.int(u64, v);
    for ([_]demon.Range{ mi.pe_intel_pdatas_vaddr_range, mi.eh_frame_header_vaddr_range, mi.raddbg_info_voff_range }) |x| try putRange(w, x);
}

fn getModuleInfo(r: *Reader) codec.Error!demon.ModuleInfo {
    var mi: demon.ModuleInfo = .{
        .arch = try r.tag(@TypeOf(@as(Event, .{}).arch)),
        .vsize = try r.int(u64),
        .entry_point_voff = try r.int(u64),
        .module_path = try r.text(),
        .debug_info_path = try r.text(),
    };
    mi.debug_info_guid = (try r.raw(16))[0..16].*;
    mi.debug_info_timestamp = try r.int(u64);
    mi.debug_info_age = try r.int(u64);
    mi.tls_index = try r.int(u64);
    mi.tls_offset = try r.int(u64);
    mi.raddbg_is_attached_marker_voff = try r.int(u64);
    mi.pe_intel_pdatas_vaddr_range = try getRange(r);
    mi.eh_frame_header_vaddr_range = try getRange(r);
    mi.raddbg_info_voff_range = try getRange(r);
    return mi;
}

/// The registers one after another, without the bytes between them, whose
/// content is anything.
pub fn putRegs(w: *Writer, b: *const RegBlock) Allocator.Error!void {
    inline for (comptime std.meta.fieldNames(RegBlock)) |name| try w.raw(std.mem.asBytes(&@field(b, name)));
}

pub fn getRegs(r: *Reader, b: *RegBlock) codec.Error!void {
    inline for (comptime std.meta.fieldNames(RegBlock)) |name| {
        const field = std.mem.asBytes(&@field(b, name));
        @memcpy(field, try r.raw(field.len));
    }
}

pub fn putThreadRegs(w: *Writer, t: ?*const ThreadRegs) Allocator.Error!void {
    try w.flag(t != null);
    const x = t orelse return;
    try w.handle(x.thread);
    try putRegs(w, &x.block);
}

pub fn getThreadRegs(r: *Reader) codec.Error!?ThreadRegs {
    if (!try r.flag()) return null;
    var x: ThreadRegs = .{ .thread = try r.handle(), .block = .{} };
    try getRegs(r, &x.block);
    return x;
}

pub fn putProcesses(w: *Writer, list: []const demon.ProcessInfo) Allocator.Error!void {
    try w.int(u32, @intCast(list.len));
    for (list) |p| {
        try w.int(u32, p.pid);
        try w.text(p.name);
    }
}

pub fn getProcesses(r: *Reader, arena: Allocator) Error![]demon.ProcessInfo {
    const out = try arena.alloc(demon.ProcessInfo, try r.count(8));
    for (out) |*p| p.* = .{ .pid = try r.int(u32), .name = try r.text() };
    return out;
}
