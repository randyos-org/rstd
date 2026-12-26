//! Process control for a debugger: processes launched or attached, run
//! with traps until their next events, their memory and threads' registers
//! read and written, and halted. A port of the RAD Debugger's `src/demon`
//! (`demon.h`, `demon.c`, the tables of `demon.mdesk`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The types
//! here are the same on every system; `Demon` does the work, on x64
//! Windows only (`src/_os/windows/demon`), and is `void` elsewhere.

const std = @import("std");
const sysinfo = @import("builtin");
const arch_mod = @import("../arch/__root__.zig");

const Arch = arch_mod.Arch;

/// Whether `Demon` is here: x64 Windows, as the reference's.
pub const has_demon = sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64;

/// The Windows debugger, or `void` where there is none.
pub const Demon = if (has_demon) @import("../_os/windows/demon/Demon.zig") else void;

/// The same operations on another machine, over a connection.
pub const link = @import("link/__root__.zig");

/// A process, thread or module, as an index and a generation, so a handle
/// to something gone matches nothing; `DMN_Handle`.
pub const Handle = extern struct {
    index: u32 = 0,
    gen: u32 = 0,

    pub const zero: Handle = .{};

    /// `dmn_handle_match`.
    pub fn eql(a: Handle, b: Handle) bool {
        return a.index == b.index and a.gen == b.gen;
    }

    pub fn isZero(h: Handle) bool {
        return h.eql(zero);
    }
};

/// `DMN_EventKind`.
pub const EventKind = enum(u8) {
    null,
    @"error",
    handshake_complete,
    create_process,
    exit_process,
    create_thread,
    exit_thread,
    load_module,
    unload_module,
    module_debug_info,
    breakpoint,
    trap,
    single_step,
    exception,
    halt,
    memory,
    debug_string,
    set_thread_name,
    set_thread_color,
    set_breakpoint,
    unset_breakpoint,
    set_vaddr_range_note,
};

/// `DMN_ErrorKind`.
pub const ErrorKind = enum(u8) { null, not_attached, unexpected_failure, invalid_handle };

/// `DMN_MemoryEventKind`.
pub const MemoryEventKind = enum(u8) { null, commit, reserve, decommit, release };

/// `DMN_ExceptionKind`.
pub const ExceptionKind = enum(u8) { null, memory_read, memory_write, memory_execute, cpp_throw };

/// A range of addresses `[min, max)`; `Rng1U64`.
pub const Range = struct {
    min: u64 = 0,
    max: u64 = 0,

    pub fn len(r: Range) u64 {
        return r.max -| r.min;
    }
};

/// What a loaded image says about itself; `DMN_ModuleInfo`.
pub const ModuleInfo = struct {
    arch: Arch = .null,
    vsize: u64 = 0,
    entry_point_voff: u64 = 0,
    module_path: []const u8 = "",
    /// Where its debug information is, and what identifies it.
    debug_info_path: []const u8 = "",
    debug_info_guid: [16]u8 = @splat(0),
    debug_info_timestamp: u64 = 0,
    debug_info_age: u64 = 0,
    tls_index: u64 = 0,
    tls_offset: u64 = 0,
    /// Where its unwind tables are once loaded.
    pe_intel_pdatas_vaddr_range: Range = .{},
    eh_frame_header_vaddr_range: Range = .{},
    /// The RAD Debugger's own sections, `.raddbg` and `.rdbgia`.
    raddbg_info_voff_range: Range = .{},
    raddbg_is_attached_marker_voff: u64 = 0,
};

/// `DMN_Event`; its strings and module info live in the arena it was
/// made in.
pub const Event = struct {
    kind: EventKind = .null,
    error_kind: ErrorKind = .null,
    memory_kind: MemoryEventKind = .null,
    exception_kind: ExceptionKind = .null,
    process: Handle = .zero,
    /// Of a module's load or unload the one that did it; none where the
    /// process ends or is let go.
    thread: Handle = .zero,
    module: Handle = .zero,
    arch: Arch = .null,
    address: u64 = 0,
    size: u64 = 0,
    string: []const u8 = "",
    /// The exception code, or a process or thread ID.
    code: u32 = 0,
    /// `TrapFlags` for `set_breakpoint`, the exception's flags otherwise.
    flags: u32 = 0,
    instruction_pointer: u64 = 0,
    stack_pointer: u64 = 0,
    user_data: u64 = 0,
    exception_repeated: bool = false,
    /// The first of an exception's parameters, where it has some.
    exception_params: [4]u64 = @splat(0),
    exception_param_count: u8 = 0,
    module_info: ?*const ModuleInfo = null,
    tls_root_vaddr: u64 = 0,

    /// A copy whose strings and module info are `arena`'s;
    /// `dmn_event_deep_copy`.
    pub fn clone(e: Event, arena: std.mem.Allocator) std.mem.Allocator.Error!Event {
        var c = e;
        c.string = try arena.dupe(u8, e.string);
        if (e.module_info) |mi| {
            const m = try arena.create(ModuleInfo);
            m.* = mi.*;
            m.module_path = try arena.dupe(u8, mi.module_path);
            m.debug_info_path = try arena.dupe(u8, mi.debug_info_path);
            c.module_info = m;
        }
        return c;
    }
};

/// `DMN_TrapFlags`: none for a software trap, otherwise a hardware one.
pub const TrapFlags = struct {
    pub const break_on_write: u32 = 1 << 0;
    pub const break_on_read: u32 = 1 << 1;
    pub const break_on_execute: u32 = 1 << 2;
};

/// A place to stop at: a software trap where `flags` is 0, a hardware
/// breakpoint of `size` bytes otherwise; `DMN_Trap`.
pub const Trap = struct {
    process: Handle,
    vaddr: u64,
    id: u64 = 0,
    flags: u32 = 0,
    size: u32 = 0,
};

/// How a run goes; `DMN_RunCtrls`, its trap chunk list a slice.
pub const RunCtrls = struct {
    /// Resumed alone first, then the rest.
    priority_thread: Handle = .zero,
    /// Stepped one instruction, all others frozen.
    single_step_thread: Handle = .zero,
    /// The threads or processes frozen, or the only ones run.
    run_entities: []const Handle = &.{},
    traps: []const Trap = &.{},
    ignore_previous_exception: bool = false,
    /// Not the reference's: the program, stopped at an exception it did not
    /// handle, is given it again, which ends it, instead of trying again.
    /// Not where `ignore_previous_exception` is set.
    give_last_chance: bool = false,
    run_entities_are_unfrozen: bool = false,
    run_entities_are_processes: bool = false,
    /// Not the reference's: each debug string is an event of its own, the
    /// program stopped at it, instead of those of a tenth of a second in
    /// one, so that they can be told among the program's other output.
    debug_strings_apart: bool = false,
    /// Not the reference's: how long the run goes on with nothing to report,
    /// in milliseconds, before it ends without an event; null for as long as
    /// it takes. A halt under way is waited for.
    time_limit_ms: ?u64 = null,
};

/// How a process is launched; the reference's `ProcessLaunchParams`, and
/// RIPTIDE's: no console window, and the jobs to put it in.
pub const LaunchParams = struct {
    /// The program, then its arguments.
    cmd_line: []const []const u8,
    /// Its working folder.
    path: []const u8,
    /// `NAME=value` strings.
    env: []const []const u8 = &.{},
    /// Adds the debugger's own environment (and `_NO_DEBUG_HEAP=1`).
    inherit_env: bool = true,
    debug_subprocesses: bool = false,
    /// Windows `HANDLE`s for its standard streams, inherited; null for its
    /// own.
    stdin: ?*anyopaque = null,
    stdout: ?*anyopaque = null,
    stderr: ?*anyopaque = null,
    /// Not the reference's: starts a console program without a console
    /// window (`CREATE_NO_WINDOW`).
    no_window: bool = false,
    /// Not the reference's: gives a console program a console window of its
    /// own even where the debugger has a console (`CREATE_NEW_CONSOLE`);
    /// its standard streams are that console's. Not with `no_window`.
    new_console: bool = false,
    /// Not the reference's: a job object (a Windows `HANDLE`) the process
    /// is put in as it is created.
    job: ?*anyopaque = null,
    /// A job for this process alone, empty yet, which nests in `job`.
    inner_job: ?*anyopaque = null,
};

/// What a page of memory may be used for; `AccessFlags`.
pub const Access = struct {
    read: bool = false,
    write: bool = false,
    execute: bool = false,
};

/// `DMN_ProcessInfo`.
pub const ProcessInfo = struct {
    name: []const u8,
    pid: u32,
};

test {
    _ = link;
    _ = @import("_test/demon.zig");
    if (has_demon) _ = Demon;
}
