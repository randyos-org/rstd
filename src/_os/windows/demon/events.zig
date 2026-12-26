//! Windows's debug events turned into the debugger's: the event switch of
//! the RAD Debugger's `dmn_ctrl_run` (`src/win32/demon/win32_demon.c`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const Demon = @import("Demon.zig");
const entity = @import("entity.zig");
const memory = @import("memory.zig");
const context = @import("context.zig");
const codes = @import("codes.zig");
const run_mod = @import("run.zig");
const attach_mod = @import("attach.zig");

const kernel32 = win32.kernel32;
const debug = win32.system.diagnostics.debug;
const Allocator = std.mem.Allocator;
const Event = demon.Event;
const Entity = entity.Entity;
const Store = entity.Store;
const Run = run_mod.Run;
const Exception = codes.Exception;

fn addr(p: ?*anyopaque) u64 {
    return if (p) |q| @intFromPtr(q) else 0;
}

fn handleOf(e: ?*Entity) demon.Handle {
    return if (e) |x| Store.handleOf(x) else .zero;
}

pub fn handle(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    switch (evt.dwDebugEventCode) {
        .CREATE_PROCESS_DEBUG_EVENT => try createProcess(r, evt),
        .EXIT_PROCESS_DEBUG_EVENT => try exitProcess(r, evt),
        .CREATE_THREAD_DEBUG_EVENT => try createThread(r, evt),
        .EXIT_THREAD_DEBUG_EVENT => try exitThread(r, evt),
        .LOAD_DLL_DEBUG_EVENT => try loadDll(r, evt),
        .UNLOAD_DLL_DEBUG_EVENT => try unloadDll(r, evt),
        .EXCEPTION_DEBUG_EVENT => try exception(r, evt),
        .OUTPUT_DEBUG_STRING_EVENT => try debugString(r, evt),
        .RIP_EVENT => {
            // a "system debugging error"
            const d = r.d;
            _ = try r.push(.{
                .kind = .exception,
                .process = handleOf(d.entities.fromKindId(.process, evt.dwProcessId)),
                .thread = handleOf(d.entities.fromKindId(.thread, evt.dwThreadId)),
            });
        },
    }
}

fn createProcess(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const asked = d.new_process_pending;
    d.new_process_pending = false;
    const attached = asked and d.attach_pending;
    if (asked) d.attach_pending = false;
    const info = evt.u.CreateProcessInfo;
    const ph = info.hProcess orelse return;
    const base = addr(info.lpBaseOfImage);
    const name_vaddr = addr(info.lpImageName);
    const unicode = info.fUnicode != 0;
    const mi = try memory.moduleInfo(r.arena, .{
        .file = info.hFile,
        .process = ph,
        .is_main = true,
        .name_pointer_vaddr = name_vaddr,
        .name_is_unicode = unicode,
    }, base, 0);
    if (!asked and std.ascii.eqlIgnoreCase(std.fs.path.basenameWindows(mi.module_path), "conhost.exe")) return letGo(d, evt);

    // the main module and thread come with the process, not as events
    const process = try d.entities.alloc(d.gpa, d.entities.root(), .process, evt.dwProcessId);
    process.handle = ph;
    process.arch = mi.arch;
    process.attached = attached;
    const module = try d.entities.alloc(d.gpa, process, .module, base);
    module.handle = info.hFile;
    module.arch = mi.arch;
    module.vaddr_range = .{ .min = base, .max = base + mi.vsize };
    module.is_main = true;
    module.address_of_name_pointer = name_vaddr;
    module.name_is_unicode = unicode;
    module.tls_index = mi.tls_index;
    const thread = try d.entities.alloc(d.gpa, process, .thread, evt.dwThreadId);
    thread.handle = info.hThread;
    thread.arch = mi.arch;
    thread.thread_local_base = memory.threadBlock(ph, mi.arch, addr(info.lpThreadLocalBase));
    const stack_base = memory.stackBaseVaddr(ph, mi.arch, thread.thread_local_base);
    const tls_root = memory.tlsRootVaddr(mi.arch, thread.thread_local_base);

    // suspended, as every thread is between runs
    _ = kernel32.SuspendThread(info.hThread);

    attach_mod.putHaltCode(process);
    d.updateHaltTarget();

    const p = Store.handleOf(process);
    _ = try r.push(.{ .kind = .create_process, .process = p, .arch = mi.arch, .code = evt.dwProcessId, .size = std.heap.pageSize() });
    _ = try r.push(.{
        .kind = .create_thread,
        .process = p,
        .thread = Store.handleOf(thread),
        .arch = mi.arch,
        .code = evt.dwThreadId,
        .stack_pointer = stack_base,
        .tls_root_vaddr = tls_root,
    });
    _ = try r.push(.{
        .kind = .load_module,
        .process = p,
        .thread = Store.handleOf(thread),
        .module = Store.handleOf(module),
        .arch = mi.arch,
        .address = base,
        .size = mi.vsize,
        .string = mi.module_path,
        .module_info = mi,
    });
}

/// The host of a console, which a program debugged started, goes on by
/// itself, where the reference debugs it: its window would stand still at
/// each stop.
fn letGo(d: *Demon, evt: *const debug.DEBUG_EVENT) void {
    if (evt.u.CreateProcessInfo.hFile) |f| _ = kernel32.CloseHandle(f);
    // its first event is answered by letting it go
    d.resume_needed = false;
    d.resume_pid = 0;
    d.resume_tid = 0;
    _ = kernel32.DebugActiveProcessStop(evt.dwProcessId);
}

fn exitProcess(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    // not continued: the next run waits for another event
    if (evt.dwProcessId == d.resume_pid) {
        d.resume_needed = false;
        d.resume_pid = 0;
        d.resume_tid = 0;
    }
    var halted = false;
    if (d.entities.fromKindId(.process, evt.dwProcessId)) |process| {
        const p = Store.handleOf(process);
        halted = r.pending_halt and d.isHalting(p);
        var it = process.children();
        while (it.nextEntity()) |c| {
            switch (c.kind) {
                .thread => _ = try r.push(.{ .kind = .exit_thread, .process = p, .thread = Store.handleOf(c) }),
                .module => _ = try r.push(.{ .kind = .unload_module, .process = p, .module = Store.handleOf(c) }),
                else => {},
            }
        }
        _ = try r.push(.{ .kind = .exit_process, .process = p, .code = evt.u.ExitProcess.dwExitCode });
        d.entities.release(process);
    }
    _ = kernel32.DebugActiveProcessStop(evt.dwProcessId);
    d.updateHaltTarget();
    // the last thread of a process has no event of its own: where that was
    // the halting one, the run would wait for it without an end
    if (halted) {
        r.pending_halt = false;
        if (d.halt_target != null) _ = try r.push(.{ .kind = .halt });
    }
}

fn createThread(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const process = d.entities.fromKindId(.process, evt.dwProcessId) orelse return;
    const info = evt.u.CreateThread;
    const is_halter = evt.dwThreadId == d.halter_tid.load(.acquire);
    const thread = try d.entities.alloc(d.gpa, process, .thread, evt.dwThreadId);
    thread.handle = info.hThread;
    thread.arch = process.arch;
    thread.thread_local_base = if (process.handle) |h| memory.threadBlock(h, thread.arch, addr(info.lpThreadLocalBase)) else 0;

    // the halting thread runs and keeps the run going until it exits;
    // others are suspended as they come
    if (is_halter) {
        r.pending_halt = true;
        try r.run_threads.append(r.scratch, Store.handleOf(thread));
        return;
    }
    _ = kernel32.SuspendThread(info.hThread);
    const ph = process.handle orelse return;
    const name = if (info.hThread) |h| try memory.threadName(r.arena, h) else "";
    _ = try r.push(.{
        .kind = .create_thread,
        .process = Store.handleOf(process),
        .thread = Store.handleOf(thread),
        .arch = thread.arch,
        .code = evt.dwThreadId,
        .string = name,
        .stack_pointer = memory.stackBaseVaddr(ph, thread.arch, thread.thread_local_base),
        .tls_root_vaddr = memory.tlsRootVaddr(thread.arch, thread.thread_local_base),
    });
}

fn exitThread(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const thread = d.entities.fromKindId(.thread, evt.dwThreadId) orelse return;
    if (evt.dwThreadId == d.halter_tid.load(.acquire)) {
        _ = try r.push(.{ .kind = .halt });
        r.pending_halt = false;
        r.keep_going = false;
        d.haltDone();
    } else {
        _ = try r.push(.{
            .kind = .exit_thread,
            .process = handleOf(thread.parent),
            .thread = Store.handleOf(thread),
            .code = evt.u.ExitThread.dwExitCode,
        });
    }
    d.entities.release(thread);
}

fn loadDll(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const info = evt.u.LoadDll;
    const process = d.entities.fromKindId(.process, evt.dwProcessId) orelse {
        if (info.hFile) |f| _ = kernel32.CloseHandle(f);
        return;
    };
    const ph = process.handle orelse return;
    const base = addr(info.lpBaseOfDll);
    const name_vaddr = addr(info.lpImageName);
    const unicode = info.fUnicode != 0;
    const mi = try memory.moduleInfo(r.arena, .{
        .file = info.hFile,
        .process = ph,
        .name_pointer_vaddr = name_vaddr,
        .name_is_unicode = unicode,
    }, base, 0);
    const module = try d.entities.alloc(d.gpa, process, .module, base);
    module.handle = info.hFile;
    module.arch = mi.arch;
    module.vaddr_range = .{ .min = base, .max = base + mi.vsize };
    module.address_of_name_pointer = name_vaddr;
    module.name_is_unicode = unicode;
    module.tls_index = mi.tls_index;
    _ = try r.push(.{
        .kind = .load_module,
        .process = Store.handleOf(process),
        .thread = handleOf(d.entities.fromKindId(.thread, evt.dwThreadId)),
        .module = Store.handleOf(module),
        .arch = mi.arch,
        .address = base,
        .size = mi.vsize,
        .string = mi.module_path,
        .module_info = mi,
    });
}

fn unloadDll(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    // spurious unloads of modules never seen happen, perhaps by antivirus
    const module = d.entities.fromKindId(.module, addr(evt.u.UnloadDll.lpBaseOfDll)) orelse return;
    const thread = handleOf(d.entities.fromKindId(.thread, evt.dwThreadId));
    _ = try r.push(.{ .kind = .unload_module, .process = handleOf(module.parent), .thread = thread, .module = Store.handleOf(module) });
    d.entities.release(module);
}

fn debugString(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const process = d.entities.fromKindId(.process, evt.dwProcessId);
    const p = handleOf(process);
    const info = evt.u.DebugString;
    const buf = try r.scratch.alloc(u8, info.nDebugStringLength);
    @memset(buf, 0);
    if (process) |pe| if (pe.handle) |h| {
        _ = memory.read(h, addr(@ptrCast(info.lpDebugStringData)), buf);
    };
    var s: []const u8 = buf;
    if (s.len != 0 and s[s.len - 1] == 0) s = s[0 .. s.len - 1];

    // one event per process in a row, its strings joined
    if (r.debug_strings_event) |i| {
        if (!r.list.items[i].process.eql(p)) try r.flushDebugStrings();
    }
    if (r.debug_strings_event == null) {
        _ = try r.push(.{ .kind = .debug_string, .process = p, .thread = handleOf(d.entities.fromKindId(.thread, evt.dwThreadId)) });
        r.debug_strings_event = r.list.items.len - 1;
    }
    try r.debug_strings.appendSlice(r.scratch, s);
    r.keep_going = !r.ctrls.debug_strings_apart and r.debug_strings.items.len < 4096;
}

fn exception(r: *Run, evt: *const debug.DEBUG_EVENT) Allocator.Error!void {
    const d = r.d;
    const thread = d.entities.fromKindId(.thread, evt.dwThreadId) orelse return;
    const process = thread.parent orelse return;
    const ph = process.handle orelse return;
    const edi = &evt.u.Exception;
    const rec = &edi.ExceptionRecord;
    const raw: u32 = @backingInt(rec.ExceptionCode);
    const code = codes.fromWow64(raw);
    const ip = addr(rec.ExceptionAddress);
    const p = Store.handleOf(process);

    // the loader's breakpoint, which says the debugger is attached
    var first_bp = false;
    if (!process.did_first_bp and code == Exception.breakpoint) {
        // the 64-bit loader's comes first in a 32-bit program, then its own
        if (process.arch == .x86 and raw == code and !process.attached) return;
        process.did_first_bp = true;
        first_bp = true;
    }
    const is_trap = !first_bp and (code == Exception.breakpoint or code == Exception.stack_buffer_overrun);

    // A trap is the caller's, or one in the program's code; any other is
    // one this thread hit in an earlier run, queued since, and skipped.
    // The caller's and those skipped had their int3 run, so it goes back.
    var user_trap: ?u64 = null;
    if (is_trap) for (r.ctrls.traps) |t| {
        if (t.process.eql(p) and t.vaddr == ip) {
            user_trap = t.id;
            break;
        }
    };
    var explicit = false;
    if (is_trap and user_trap == null) explicit = memory.isInt3(ph, ip);
    if ((user_trap != null or (is_trap and !explicit)) and context.supports(thread.arch)) {
        if (thread.handle) |h| try context.setIp(d.gpa, h, codes.archOf(raw), ip);
    }
    if (is_trap and user_trap == null and !explicit) return;

    const e = try r.push(.{
        .kind = .exception,
        .process = p,
        .thread = Store.handleOf(thread),
        .code = code,
        .flags = rec.ExceptionFlags,
        .instruction_pointer = ip,
        .user_data = user_trap orelse 0,
    });
    const info = rec.ExceptionInformation;
    const n = rec.NumberParameters;
    const first_chance = edi.dwFirstChance != 0;
    e.exception_param_count = @intCast(@min(n, e.exception_params.len));
    for (e.exception_params[0..e.exception_param_count], info[0..e.exception_param_count]) |*to, from| to.* = from;
    switch (code) {
        Exception.breakpoint => e.kind = if (first_bp) .handshake_complete else if (user_trap != null) .breakpoint else .trap,
        // with `FastFail.control_invalid_return_address`, a shadow stack
        // violation, which the reference leaves for later as well
        Exception.stack_buffer_overrun => e.kind = .trap,
        Exception.single_step => try singleStep(r, thread, e),
        Exception.throw => {
            if (n >= 3) e.stack_pointer = info[1];
            e.exception_kind = .cpp_throw;
            e.exception_repeated = !first_chance;
            d.exception_not_handled = first_chance;
            d.exception_last_chance = !first_chance;
        },
        Exception.access_violation, Exception.in_page_error => {
            if (n >= 2) {
                e.exception_kind = switch (info[0]) {
                    0 => .memory_read,
                    1 => .memory_write,
                    8 => .memory_execute,
                    else => .null,
                };
                e.address = info[1];
            }
            e.exception_repeated = !first_chance;
            d.exception_not_handled = first_chance;
            d.exception_last_chance = !first_chance;
        },
        Exception.set_thread_name => if (n >= 2) {
            const name = try memory.cstring(r.arena, ph, info[1]);
            e.kind = .set_thread_name;
            e.string = name[0..@min(name.len, 4096)];
            if (n > 2) e.code = @truncate(info[2]);
        },
        Exception.raddbg_set_thread_color => {
            e.kind = .set_thread_color;
            e.code = @truncate(info[0]);
            e.user_data = info[1];
        },
        Exception.raddbg_set_breakpoint => {
            e.kind = if (info[5] != 0) .set_breakpoint else .unset_breakpoint;
            e.address = info[0];
            e.size = info[1];
            if (info[2] != 0) e.flags |= demon.TrapFlags.break_on_read;
            if (info[3] != 0) e.flags |= demon.TrapFlags.break_on_write;
            if (info[4] != 0) e.flags |= demon.TrapFlags.break_on_execute;
        },
        Exception.raddbg_set_vaddr_range_note => {
            // the name's size is the program's word; kept to 64 KiB
            const name = try r.arena.alloc(u8, @min(info[3], 1 << 16));
            @memset(name, 0);
            _ = memory.read(ph, info[2], name);
            e.kind = .set_vaddr_range_note;
            e.address = info[0];
            e.size = info[1];
            e.string = name;
        },
        Exception.raddbg_load_module => {
            const vaddr = info[0];
            const mi = try memory.moduleInfo(r.arena, .{ .process = ph, .name_pointer_vaddr = info[2] }, vaddr, info[3]);
            const size = @max(mi.vsize, info[1]);
            const module = try d.entities.alloc(d.gpa, process, .module, vaddr);
            module.arch = process.arch;
            module.vaddr_range = .{ .min = vaddr, .max = vaddr + size };
            module.address_of_name_pointer = info[2];
            module.tls_index = mi.tls_index;
            e.kind = .load_module;
            e.module = Store.handleOf(module);
            e.arch = mi.arch;
            e.address = vaddr;
            e.size = size;
            e.string = mi.module_path;
            e.module_info = mi;
        },
        else => {
            e.exception_repeated = !first_chance;
            d.exception_not_handled = first_chance;
            d.exception_last_chance = !first_chance;
        },
    }
}

/// A single step, or a data breakpoint, which comes as one: then DR6 says
/// which debug register was hit.
fn singleStep(r: *Run, thread: *Entity, e: *Event) Allocator.Error!void {
    e.kind = .single_step;
    var index: usize = 0;
    if (context.supports(thread.arch)) if (thread.handle) |h| {
        const regs: context.DebugRegs = try context.readDebugRegs(r.d.gpa, h) orelse .{};
        if (regs.dr6 & 0xf != 0) {
            e.kind = .breakpoint;
            for (regs.addrs, 0..) |a, i| {
                const enabled = regs.dr7 & (@as(u64, 1) << @intCast(2 * i)) != 0;
                if (enabled and regs.dr6 & (@as(u64, 1) << @intCast(i)) != 0) {
                    index = i;
                    e.address = a;
                    break;
                }
            }
        }
    };
    const process = thread.parent orelse return;
    const p = Store.handleOf(process);
    for (r.flagged.items) |task| {
        if (!task.process.eql(p)) continue;
        if (index < task.traps.items.len) e.user_data = task.traps.items[index].id;
        break;
    }
}
