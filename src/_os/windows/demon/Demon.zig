//! The Windows debugger: launches or attaches to processes, runs them with
//! traps until their next events (`run`), reads and writes their memory and
//! their threads' registers, and halts them. A port of the RAD Debugger's
//! `src/win32/demon/win32_demon.c` (`dmn_init`, the `dmn_ctrl_*`
//! operations, `dmn_halt`, `dmn_access_*` and the process and thread
//! functions; `dmn_ctrl_run` is `run.zig`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The
//! reference's globals are a value of this type here.
//!
//! One thread controls: it calls `ctrlBegin`, then launches, attaches,
//! runs, kills and detaches. Between runs, other threads read and write
//! memory and registers; the control thread keeps them out during a run
//! with `exclusiveAccessBegin` and `exclusiveAccessEnd`, and they then get
//! nothing. Any thread may `halt`. Windows ends the processes being
//! debugged when the control thread exits.

const Demon = @This();

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const arch = @import("../../../arch/__root__.zig");
const entity = @import("entity.zig");
const env_block = @import("env_block.zig");
const memory = @import("memory.zig");
const context = @import("context.zig");
const dump = @import("dump.zig");
const run_mod = @import("run.zig");
const attach_mod = @import("attach.zig");

const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const vmem = win32.system.memory;
const tool_help = win32.system.diagnostics.tool_help;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;
const Handle = demon.Handle;
const Entity = entity.Entity;
const Store = entity.Store;

/// The code put into each process for halting: a `ret`, then `int3`s;
/// `W32_DMN_INJECTED_CODE_SIZE`.
pub const injected_code_size = 32;

/// The process a halt goes to, kept by the control thread so that a
/// halting thread reads no entity; not the reference's, which reads them.
pub const HaltTarget = struct { process: Handle, handle: HANDLE, injection_address: u64 };

gpa: Allocator,
entities: Store = .{},
/// This process's environment, `NAME=value` in UTF-8.
env_strings: std.ArrayList([]u8) = .empty,
ctrl_tid: std.atomic.Value(u32) = .init(0),
access_lock: threading.RTL_SRWLOCK = .{ .Ptr = null },
access_running: bool = false,
/// Detached, waiting for `run` to report them gone.
detach_processes: std.ArrayList(Handle) = .empty,
/// Read while a process was let go, for the next runs.
waiting_events: std.ArrayList(win32.system.diagnostics.debug.DEBUG_EVENT) = .empty,
new_process_pending: bool = false,
/// The process pending is one attached to.
attach_pending: bool = false,
exception_not_handled: bool = false,
/// The exception stopped at came again, the program not having handled it.
exception_last_chance: bool = false,
/// The debug event to continue at the next run.
resume_needed: bool = false,
resume_pid: u32 = 0,
resume_tid: u32 = 0,
/// Guards `halt_target` and `halter_process`.
halt_lock: threading.RTL_SRWLOCK = .{ .Ptr = null },
halt_target: ?HaltTarget = null,
halter_process: Handle = .zero,
/// The injected thread a halt waits for, 0 for none.
halter_tid: std.atomic.Value(u32) = .init(0),

/// `dmn_init`.
pub fn init(gpa: Allocator) Allocator.Error!Demon {
    var d: Demon = .{ .gpa = gpa };
    errdefer d.deinit();
    _ = try d.entities.alloc(gpa, null, .root, 0);
    const block = kernel32.GetEnvironmentStringsW() orelse return d;
    defer _ = kernel32.FreeEnvironmentStringsW(block);
    var i: usize = 0;
    while (block[i] != 0) {
        const s = std.mem.sliceTo(block[i..], 0);
        i += s.len + 1;
        try d.env_strings.ensureUnusedCapacity(gpa, 1);
        const utf8 = std.unicode.utf16LeToUtf8Alloc(gpa, s) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        d.env_strings.appendAssumeCapacity(utf8);
    }
    return d;
}

/// Frees what `init` and the runs made; processes still being debugged
/// are left as they are.
pub fn deinit(d: *Demon) void {
    for (d.env_strings.items) |s| d.gpa.free(s);
    d.env_strings.deinit(d.gpa);
    d.detach_processes.deinit(d.gpa);
    d.waiting_events.deinit(d.gpa);
    var it = d.processes();
    while (it.nextEntity()) |p| d.entities.release(p);
    d.entities.deinit(d.gpa);
}

/// Makes the calling thread the control thread; `dmn_ctrl_begin`.
pub fn ctrlBegin(d: *Demon) void {
    d.ctrl_tid.store(kernel32.GetCurrentThreadId(), .release);
}

fn isCtrlThread(d: *Demon) bool {
    return d.ctrl_tid.load(.acquire) == kernel32.GetCurrentThreadId();
}

/// Keeps other threads out of memory and registers until
/// `exclusiveAccessEnd`; `dmn_ctrl_exclusive_access_begin`.
pub fn exclusiveAccessBegin(d: *Demon) void {
    kernel32.AcquireSRWLockExclusive(&d.access_lock);
    d.access_running = true;
    kernel32.ReleaseSRWLockExclusive(&d.access_lock);
}

/// `dmn_ctrl_exclusive_access_end`.
pub fn exclusiveAccessEnd(d: *Demon) void {
    kernel32.AcquireSRWLockExclusive(&d.access_lock);
    d.access_running = false;
    kernel32.ReleaseSRWLockExclusive(&d.access_lock);
}

/// Begins a use of the entities from any thread: true where they may be
/// used; `accessClose` follows either way; `dmn_access_open`.
pub fn accessOpen(d: *Demon) bool {
    if (d.isCtrlThread()) return true;
    kernel32.AcquireSRWLockExclusive(&d.access_lock);
    return !d.access_running;
}

/// `dmn_access_close`.
pub fn accessClose(d: *Demon) void {
    if (!d.isCtrlThread()) kernel32.ReleaseSRWLockExclusive(&d.access_lock);
}

/// The processes, under the root.
pub fn processes(d: *Demon) entity.Children {
    return d.entities.root().children();
}

/// The OS handle of the process or thread `h` names, if it is one.
fn osHandle(d: *Demon, h: Handle, kind: entity.Kind) ?HANDLE {
    const e = d.entities.fromHandle(h) orelse return null;
    return if (e.kind == kind) e.handle else null;
}

pub const AttachError = attach_mod.AttachError;
pub const DumpException = dump.Exception;
pub const DumpError = dump.Error;

pub const LaunchError = Allocator.Error || error{
    /// Text that is not UTF-8.
    InvalidUtf8,
    /// Windows could not start the program.
    StartFailed,
    /// The process could not be put in `LaunchParams.job` or `inner_job`.
    CannotAssignJob,
};

/// Starts a program to debug; its ID. Its first events come from the next
/// `run`. `dmn_ctrl_launch`, whose `bInheritHandles` of 1 is kept.
pub fn launch(d: *Demon, params: demon.LaunchParams) LaunchError!u32 {
    var scratch_state = std.heap.ArenaAllocator.init(d.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    // the program quoted, with backslashes, then its arguments as they are
    var cmd: std.ArrayList(u8) = .empty;
    if (params.cmd_line.len != 0) {
        try cmd.append(scratch, '"');
        for (params.cmd_line[0]) |c| try cmd.append(scratch, if (c == '/') '\\' else c);
        try cmd.append(scratch, '"');
        for (params.cmd_line[1..]) |arg| {
            try cmd.append(scratch, ' ');
            try cmd.appendSlice(scratch, arg);
        }
    }

    const own: []const []const u8 = if (params.inherit_env) &.{"_NO_DEBUG_HEAP=1"} else &.{};
    const inherited: []const []u8 = if (params.inherit_env) d.env_strings.items else &.{};
    const env = try env_block.make(scratch, params.env, &.{ own, inherited });

    const cmd16 = try std.unicode.utf8ToUtf16LeAllocZ(scratch, cmd.items);
    const dir16: ?[*:0]const u16 = if (params.path.len == 0) null else (try std.unicode.utf8ToUtf16LeAllocZ(scratch, params.path)).ptr;

    var flags: threading.PROCESS_CREATION_FLAGS = .{ .CREATE_UNICODE_ENVIRONMENT = 1 };
    if (params.debug_subprocesses) flags.DEBUG_PROCESS = 1 else flags.DEBUG_ONLY_THIS_PROCESS = 1;
    if (params.no_window) flags.CREATE_NO_WINDOW = 1;
    if (params.new_console) flags.CREATE_NEW_CONSOLE = 1;
    var startup = std.mem.zeroes(threading.STARTUPINFOW);
    startup.cb = @sizeOf(threading.STARTUPINFOW);
    if (params.stdout) |h| startup.hStdOutput = h;
    if (params.stderr) |h| startup.hStdError = h;
    if (params.stdin) |h| startup.hStdInput = h;
    if (params.stdout != null or params.stderr != null or params.stdin != null) startup.dwFlags.USESTDHANDLES = 1;
    var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
    if (kernel32.CreateProcessW(null, cmd16.ptr, null, null, 1, flags, env.ptr, dir16, &startup, &info) == 0) return error.StartFailed;
    defer if (info.hThread) |h| {
        _ = kernel32.CloseHandle(h);
    };
    const process = info.hProcess orelse return error.StartFailed;
    defer _ = kernel32.CloseHandle(process);

    // the process runs no code of its own until its first event is answered
    for ([_]?*anyopaque{ params.job, params.inner_job }) |opt| {
        const job = opt orelse continue;
        if (kernel32.AssignProcessToJobObject(job, process) == 0) {
            _ = kernel32.DebugActiveProcessStop(info.dwProcessId);
            _ = kernel32.TerminateProcess(process, 0xffffffff);
            return error.CannotAssignJob;
        }
    }
    d.new_process_pending = true;
    return info.dwProcessId;
}

/// Attaches to a running process; its first events come from the next
/// `run`; `dmn_ctrl_attach`.
pub fn attach(d: *Demon, pid: u32) AttachError!void {
    return attach_mod.attach(d, pid);
}

/// Ends a process; its exit comes from the next `run`; `dmn_ctrl_kill`.
pub fn kill(d: *Demon, process: Handle, exit_code: u32) bool {
    const h = d.osHandle(process, .process) orelse return false;
    return kernel32.TerminateProcess(h, exit_code) != 0;
}

/// Lets a process go on without the debugger, false where it cannot; the
/// next `run` reports it gone; `dmn_ctrl_detach`.
pub fn detach(d: *Demon, process: Handle) Allocator.Error!bool {
    return attach_mod.detach(d, process);
}

/// Runs the processes until their next events, in `arena`;
/// `dmn_ctrl_run`.
pub fn run(d: *Demon, arena: Allocator, ctrls: demon.RunCtrls) Allocator.Error![]demon.Event {
    return run_mod.run(d, arena, ctrls);
}

/// Points halts at the first process, after processes come or go; the
/// control thread's.
pub fn updateHaltTarget(d: *Demon) void {
    kernel32.AcquireSRWLockExclusive(&d.halt_lock);
    defer kernel32.ReleaseSRWLockExclusive(&d.halt_lock);
    d.halt_target = null;
    var it = d.processes();
    while (it.nextEntity()) |p| {
        if (p.kind != .process) continue;
        const h = p.handle orelse break;
        if (p.injection_address != 0) d.halt_target = .{ .process = Store.handleOf(p), .handle = h, .injection_address = p.injection_address };
        break;
    }
    // a halt into a process gone never ends; forget it
    if (!d.halter_process.isZero() and d.entities.fromHandle(d.halter_process) == null) {
        d.halter_process = .zero;
        d.halter_tid.store(0, .release);
    }
}

/// Keeps halts from `process`, which is about to be let go; one under way
/// goes on; the control thread's.
pub fn stopHalts(d: *Demon, process: Handle) void {
    kernel32.AcquireSRWLockExclusive(&d.halt_lock);
    defer kernel32.ReleaseSRWLockExclusive(&d.halt_lock);
    if (d.halt_target) |t| {
        if (t.process.eql(process)) d.halt_target = null;
    }
}

/// Whether a halt is under way in `process`.
pub fn isHalting(d: *Demon, process: Handle) bool {
    kernel32.AcquireSRWLockExclusive(&d.halt_lock);
    defer kernel32.ReleaseSRWLockExclusive(&d.halt_lock);
    return d.halter_process.eql(process);
}

/// Ends a halt; the control thread's.
pub fn haltDone(d: *Demon) void {
    kernel32.AcquireSRWLockExclusive(&d.halt_lock);
    defer kernel32.ReleaseSRWLockExclusive(&d.halt_lock);
    d.halter_process = .zero;
    d.halter_tid.store(0, .release);
}

/// Stops a run from any thread: starts a thread at the first process's
/// injected `ret`, whose exit ends the run with a `halt` event; false
/// where a halt is under way or there is no process; `dmn_halt`. The
/// thread is started suspended, its ID kept, then let go, so that the run
/// knows it when it comes. The two words are the reference's, which writes
/// them after the `ret`, where nothing reads them; here they go nowhere.
pub fn halt(d: *Demon, _: u64, _: u64) bool {
    kernel32.AcquireSRWLockExclusive(&d.halt_lock);
    defer kernel32.ReleaseSRWLockExclusive(&d.halt_lock);
    if (!d.halter_process.isZero()) return false;
    const t = d.halt_target orelse return false;
    const start: threading.LPTHREAD_START_ROUTINE = @ptrFromInt(t.injection_address);
    var tid: u32 = 0;
    const suspended: u32 = @bitCast(threading.THREAD_CREATION_FLAGS{ .THREAD_CREATE_SUSPENDED = 1 });
    const thread = kernel32.CreateRemoteThread(t.handle, null, 0, start, null, suspended, &tid) orelse return false;
    defer _ = kernel32.CloseHandle(thread);
    d.halter_process = t.process;
    d.halter_tid.store(tid, .release);
    _ = kernel32.ResumeThread(thread);
    return true;
}

/// Reserves memory in a process, at `vaddr` where it can, elsewhere where
/// not; its address, 0 on failure; `dmn_process_memory_reserve`.
pub fn memoryReserve(d: *Demon, process: Handle, vaddr: u64, size: u64) u64 {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return 0;
    const h = d.osHandle(process, .process) orelse return 0;
    const reserve: vmem.VIRTUAL_ALLOCATION_TYPE = .{ .RESERVE = 1 };
    const at = kernel32.VirtualAllocEx(h, @ptrFromInt(@as(usize, @intCast(vaddr))), @intCast(size), reserve, vmem.PAGE_READWRITE) orelse
        kernel32.VirtualAllocEx(h, null, @intCast(size), reserve, vmem.PAGE_READWRITE) orelse return 0;
    return @intFromPtr(at);
}

/// `dmn_process_memory_commit`.
pub fn memoryCommit(d: *Demon, process: Handle, vaddr: u64, size: u64) void {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return;
    const h = d.osHandle(process, .process) orelse return;
    _ = kernel32.VirtualAllocEx(h, @ptrFromInt(@as(usize, @intCast(vaddr))), @intCast(size), .{ .COMMIT = 1 }, vmem.PAGE_READWRITE);
}

/// `dmn_process_memory_decommit`.
pub fn memoryDecommit(d: *Demon, process: Handle, vaddr: u64, size: u64) void {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return;
    const h = d.osHandle(process, .process) orelse return;
    _ = kernel32.VirtualFreeEx(h, @ptrFromInt(@as(usize, @intCast(vaddr))), @intCast(size), .DECOMMIT);
}

/// Releases what `memoryReserve` gave; `dmn_process_memory_release`.
pub fn memoryRelease(d: *Demon, process: Handle, vaddr: u64) void {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return;
    const h = d.osHandle(process, .process) orelse return;
    _ = kernel32.VirtualFreeEx(h, @ptrFromInt(@as(usize, @intCast(vaddr))), 0, .RELEASE);
}

/// `dmn_process_memory_protect`; a write without a read is no access.
pub fn memoryProtect(d: *Demon, process: Handle, vaddr: u64, size: u64, access: demon.Access) void {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return;
    const h = d.osHandle(process, .process) orelse return;
    var old: vmem.PAGE_PROTECTION_FLAGS = .{};
    _ = kernel32.VirtualProtectEx(h, @ptrFromInt(@as(usize, @intCast(vaddr))), @intCast(size), pageFlags(access), &old);
}

fn pageFlags(a: demon.Access) vmem.PAGE_PROTECTION_FLAGS {
    if (a.execute) {
        if (a.read and a.write) return vmem.PAGE_EXECUTE_READWRITE;
        if (a.read) return vmem.PAGE_EXECUTE_READ;
        if (!a.write) return vmem.PAGE_EXECUTE;
        return vmem.PAGE_NOACCESS;
    }
    if (a.read and a.write) return vmem.PAGE_READWRITE;
    if (a.read) return vmem.PAGE_READONLY;
    return vmem.PAGE_NOACCESS;
}

/// Reads a process's memory at `vaddr` into `dst`; the count read;
/// `dmn_process_read`.
pub fn read(d: *Demon, process: Handle, vaddr: u64, dst: []u8) u64 {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return 0;
    const h = d.osHandle(process, .process) orelse return 0;
    return memory.read(h, vaddr, dst);
}

/// The first pages of a process at or past `vaddr` that can be read, or
/// their part from there on; null past the last. Not the reference's.
pub fn nextReadable(d: *Demon, process: Handle, vaddr: u64) ?demon.Range {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return null;
    const h = d.osHandle(process, .process) orelse return null;
    return memory.nextReadable(h, vaddr);
}

/// Writes `src` into a process's memory at `vaddr`; `dmn_process_write`.
pub fn write(d: *Demon, process: Handle, vaddr: u64, src: []const u8) bool {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return false;
    const h = d.osHandle(process, .process) orelse return false;
    return memory.write(h, vaddr, src);
}

/// Reads an x64 or x86 thread's registers; `dmn_thread_read_reg_block`.
pub fn readRegs(d: *Demon, thread: Handle, dst: *arch.x64.RegBlock) Allocator.Error!bool {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return false;
    const t = d.entities.fromHandle(thread) orelse return false;
    if (t.kind != .thread or !context.supports(t.arch)) return false;
    return context.readRegBlock(d.gpa, t.handle orelse return false, t.arch, dst);
}

/// Writes an x64 or x86 thread's registers; `dmn_thread_write_reg_block`.
pub fn writeRegs(d: *Demon, thread: Handle, src: *const arch.x64.RegBlock) Allocator.Error!bool {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return false;
    const t = d.entities.fromHandle(thread) orelse return false;
    if (t.kind != .thread or !context.supports(t.arch)) return false;
    return context.writeRegBlock(d.gpa, t.handle orelse return false, t.arch, src);
}

pub const DumpOptions = struct {
    /// What the process is stopped at, and the thread where it happened.
    exception: ?DumpException = null,
    thread: Handle = .zero,
    /// All the process has allocated; without it the threads' stacks, what
    /// they point to and the modules' global variables.
    full_memory: bool = false,
};

/// Writes a minidump of `process`, which is stopped, to `file`, opened for
/// writing.
pub fn writeDump(d: *Demon, process: Handle, file: HANDLE, options: DumpOptions) DumpError!void {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return error.NoSuchProcess;
    const p = d.entities.fromHandle(process) orelse return error.NoSuchProcess;
    if (p.kind != .process) return error.NoSuchProcess;
    const t = if (d.entities.fromHandle(options.thread)) |t| (if (t.kind == .thread and t.parent == p) t else null) else null;
    return dump.write(d.gpa, p, t, file, options.exception, options.full_memory);
}

/// Where a module's thread-local storage is for a thread;
/// `dmn_thread_get_module_tls_vaddr`.
pub fn moduleTlsVaddr(d: *Demon, thread: Handle, module: Handle) ?u64 {
    const open = d.accessOpen();
    defer d.accessClose();
    if (!open) return null;
    const t = d.entities.fromHandle(thread) orelse return null;
    const m = d.entities.fromHandle(module) orelse return null;
    const p = t.parent orelse return null;
    const h = p.handle orelse return null;
    const size = t.arch.byteSize();
    if (t.kind != .thread or m.kind != .module or size == 0 or size > 8) return null;
    var array: u64 = 0;
    if (memory.read(h, memory.tlsRootVaddr(t.arch, t.thread_local_base), std.mem.asBytes(&array)[0..size]) != size) return null;
    var slot: u64 = 0;
    if (memory.read(h, array + m.tls_index * size, std.mem.asBytes(&slot)[0..size]) != size) return null;
    return slot;
}

/// The system's processes, by name and ID; `dmn_process_iter_*`.
pub const ProcessIter = struct {
    snapshot: HANDLE,
    count: u64 = 0,

    pub fn init() ProcessIter {
        return .{ .snapshot = kernel32.CreateToolhelp32Snapshot(.{ .SNAPPROCESS = 1 }, 0) };
    }

    pub fn deinit(it: *ProcessIter) void {
        _ = kernel32.CloseHandle(it.snapshot);
    }

    /// The next process, its name in `arena`.
    pub fn next(it: *ProcessIter, arena: Allocator) Allocator.Error!?demon.ProcessInfo {
        var entry = std.mem.zeroes(tool_help.PROCESSENTRY32W);
        entry.dwSize = @sizeOf(tool_help.PROCESSENTRY32W);
        const ok = if (it.count == 0) kernel32.Process32FirstW(it.snapshot, &entry) else kernel32.Process32NextW(it.snapshot, &entry);
        it.count += 1;
        if (ok == 0) return null;
        const name = std.unicode.utf16LeToUtf8Alloc(arena, std.mem.sliceTo(&entry.szExeFile, 0)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => try arena.dupe(u8, ""),
        };
        return .{ .name = name, .pid = entry.th32ProcessID };
    }
};

test {
    std.testing.refAllDecls(Demon);
    std.testing.refAllDecls(ProcessIter);
    std.testing.refAllDecls(memory);
    std.testing.refAllDecls(context);
    _ = env_block;
    _ = @import("_test/demon.zig");
    _ = @import("_test/attach.zig");
    _ = @import("_test/dump.zig");
    _ = @import("_test/wow64.zig");
}
