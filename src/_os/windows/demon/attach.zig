//! Attaching to a process that runs, and letting one go: `dmn_ctrl_attach`
//! and `dmn_ctrl_detach` of the RAD Debugger's
//! `src/win32/demon/win32_demon.c`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. Unlike the
//! reference's, `detach` first answers what the process's threads wait on
//! the debugger for: Windows gives an exception nobody answered back to
//! the program, which a breakpoint's ends. It also takes out the code halts run.

const std = @import("std");
const win32 = @import("win32");
const Demon = @import("Demon.zig");
const entity = @import("entity.zig");
const memory = @import("memory.zig");
const context = @import("context.zig");
const codes = @import("codes.zig");

const kernel32 = win32.kernel32;
const foundation = win32.foundation;
const debug = win32.system.diagnostics.debug;
const vmem = win32.system.memory;
const Allocator = std.mem.Allocator;
const Handle = @import("../../../demon/__root__.zig").Handle;
const Entity = entity.Entity;
const Store = entity.Store;

/// How long to wait for one more event of a process let go, and for all
/// of them.
const settle_ms = 20;
const settle_all_ms = 500;

pub const AttachError = error{
    /// No process has the ID, or a debugger has it already.
    NotRunning,
    /// Windows does not let this user debug it.
    AccessDenied,
    /// A 32-bit program, which is not debugged.
    ThirtyTwoBit,
    /// Windows could not attach for another reason.
    AttachFailed,
};

/// `Demon.attach`.
pub fn attach(d: *Demon, pid: u32) AttachError!void {
    if (kernel32.OpenProcess(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, pid)) |h| {
        defer _ = kernel32.CloseHandle(h);
        var wow: i32 = 0;
        _ = kernel32.IsWow64Process(h, &wow);
        if (wow != 0) return error.ThirtyTwoBit;
    }
    if (kernel32.DebugActiveProcess(pid) == 0) return switch (kernel32.GetLastError()) {
        .ERROR_INVALID_PARAMETER => error.NotRunning,
        .ERROR_ACCESS_DENIED => error.AccessDenied,
        else => error.AttachFailed,
    };
    d.new_process_pending = true;
}

/// `Demon.detach`.
pub fn detach(d: *Demon, process: Handle) Allocator.Error!bool {
    const p = d.entities.fromHandle(process) orelse return false;
    if (p.kind != .process) return false;
    try d.detach_processes.ensureUnusedCapacity(d.gpa, 1);
    d.stopHalts(process);
    // where it stays, halts go on
    var gone = false;
    defer if (!gone) {
        putHaltCode(p);
        d.updateHaltTarget();
    };
    var ended = try settle(d, p);
    var it = p.children();
    while (it.nextEntity()) |t| {
        if (t.kind == .thread) _ = kernel32.ResumeThread(t.handle);
    }
    // a thread suspended between its int3 and the event of it says it now
    if (!ended) ended = try settle(d, p);
    takeHaltCode(d, p);
    if (kernel32.DebugActiveProcessStop(@intCast(p.id)) == 0 and !ended) return false;
    d.detach_processes.appendAssumeCapacity(process);
    dropWaiting(d, @intCast(p.id));
    gone = true;
    return true;
}

/// Puts the code a halting thread runs, a `ret`, into `p`, where it has
/// none.
pub fn putHaltCode(p: *Entity) void {
    if (p.injection_address != 0) return;
    const h = p.handle orelse return;
    var code: [Demon.injected_code_size]u8 = @splat(0xcc);
    code[0] = 0xc3;
    const at = kernel32.VirtualAllocEx(h, null, code.len, .{ .COMMIT = 1, .RESERVE = 1 }, vmem.PAGE_EXECUTE) orelse return;
    if (memory.write(h, @intFromPtr(at), &code)) {
        p.injection_address = @intFromPtr(at);
    } else {
        _ = kernel32.VirtualFreeEx(h, at, 0, .RELEASE);
    }
}

/// Takes that code out again, but where a halt's thread may still run it.
fn takeHaltCode(d: *Demon, p: *Entity) void {
    const at = p.injection_address;
    if (at == 0 or d.isHalting(Store.handleOf(p))) return;
    const h = p.handle orelse return;
    if (kernel32.VirtualFreeEx(h, @ptrFromInt(@as(usize, @intCast(at))), 0, .RELEASE) != 0) p.injection_address = 0;
}

/// Forgets the events of a process let go: its ID may be debugged again.
fn dropWaiting(d: *Demon, pid: u32) void {
    var i: usize = 0;
    while (i < d.waiting_events.items.len) {
        const evt = &d.waiting_events.items[i];
        if (evt.dwProcessId != pid) {
            i += 1;
            continue;
        }
        const file = switch (evt.dwDebugEventCode) {
            .LOAD_DLL_DEBUG_EVENT => evt.u.LoadDll.hFile,
            .CREATE_PROCESS_DEBUG_EVENT => evt.u.CreateProcessInfo.hFile,
            else => null,
        };
        if (file) |f| _ = kernel32.CloseHandle(f);
        _ = d.waiting_events.orderedRemove(i);
    }
}

/// Answers the event `p` is stopped at and those its threads have waiting,
/// so that none waits on the debugger; whether it ended meanwhile. Other
/// processes' events wait for the next run.
fn settle(d: *Demon, p: *Entity) Allocator.Error!bool {
    const pid: u32 = @intCast(p.id);
    if (d.resume_needed and d.resume_pid == pid) {
        const code = if (d.exception_not_handled) foundation.DBG_EXCEPTION_NOT_HANDLED else foundation.DBG_CONTINUE;
        _ = kernel32.ContinueDebugEvent(pid, d.resume_tid, code);
        d.resume_needed = false;
        d.resume_pid = 0;
        d.resume_tid = 0;
        d.exception_not_handled = false;
    }
    const end = kernel32.GetTickCount64() + settle_all_ms;
    while (try nextOf(d, pid)) |evt| {
        var code = foundation.DBG_CONTINUE;
        switch (evt.dwDebugEventCode) {
            .EXCEPTION_DEBUG_EVENT => if (!try answered(d, p, &evt)) {
                code = foundation.DBG_EXCEPTION_NOT_HANDLED;
            },
            .LOAD_DLL_DEBUG_EVENT => if (evt.u.LoadDll.hFile) |f| {
                _ = kernel32.CloseHandle(f);
            },
            .EXIT_THREAD_DEBUG_EVENT => if (evt.dwThreadId == d.halter_tid.load(.acquire)) d.haltDone(),
            else => {},
        }
        _ = kernel32.ContinueDebugEvent(pid, evt.dwThreadId, code);
        if (evt.dwDebugEventCode == .EXIT_PROCESS_DEBUG_EVENT) return true;
        if (kernel32.GetTickCount64() >= end) break;
    }
    return false;
}

/// The next event waiting of process `pid`, if any.
fn nextOf(d: *Demon, pid: u32) Allocator.Error!?debug.DEBUG_EVENT {
    for (d.waiting_events.items, 0..) |e, i| {
        if (e.dwProcessId == pid) return d.waiting_events.orderedRemove(i);
    }
    while (true) {
        try d.waiting_events.ensureUnusedCapacity(d.gpa, 1);
        var evt: debug.DEBUG_EVENT = undefined;
        if (kernel32.WaitForDebugEvent(&evt, settle_ms) == 0) return null;
        if (evt.dwProcessId == pid) return evt;
        d.waiting_events.appendAssumeCapacity(evt);
    }
}

/// Whether an exception is the debugger's to answer: a step, or an int3,
/// from whose address its thread goes on where it was a trap of the last
/// run's, taken out since.
fn answered(d: *Demon, p: *Entity, evt: *const debug.DEBUG_EVENT) Allocator.Error!bool {
    const rec = &evt.u.Exception.ExceptionRecord;
    const code: u32 = @backingInt(rec.ExceptionCode);
    if (code == codes.Exception.single_step) return true;
    if (code != codes.Exception.breakpoint) return false;
    const at = @intFromPtr(rec.ExceptionAddress);
    const t = d.entities.fromKindId(.thread, evt.dwThreadId) orelse return true;
    if (p.did_first_bp and t.arch == .x64 and !memory.isInt3(p.handle orelse return true, at)) {
        if (t.handle) |h| try context.setRip(d.gpa, h, at);
    }
    return true;
}
