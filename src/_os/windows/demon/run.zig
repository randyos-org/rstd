//! A run: traps written, threads let go, Windows's debug events turned into
//! the debugger's until there are some to report, then everything put back.
//! A port of the RAD Debugger's `dmn_ctrl_run`
//! (`src/win32/demon/win32_demon.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The events
//! themselves are `events.zig`.

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const Demon = @import("Demon.zig");
const entity = @import("entity.zig");
const memory = @import("memory.zig");
const context = @import("context.zig");
const events = @import("events.zig");

const kernel32 = win32.kernel32;
const foundation = win32.foundation;
const debug = win32.system.diagnostics.debug;
const HANDLE = foundation.HANDLE;
const Allocator = std.mem.Allocator;
const Handle = demon.Handle;
const Event = demon.Event;
const Trap = demon.Trap;
const Store = entity.Store;

/// A process's traps with flags, for its threads' debug registers; the
/// first four count.
pub const FlaggedTask = struct {
    process: Handle,
    traps: std.ArrayList(Trap) = .empty,
};

/// What a run keeps while it waits for events.
pub const Run = struct {
    d: *Demon,
    /// The events' memory.
    arena: Allocator,
    scratch: Allocator,
    ctrls: demon.RunCtrls,
    list: std.ArrayList(Event) = .empty,
    flagged: std.ArrayList(FlaggedTask) = .empty,
    /// Threads to let go, and the halting thread once it comes.
    run_threads: std.ArrayList(Handle) = .empty,
    keep_going: bool = false,
    pending_halt: bool = false,
    /// Debug strings gathered for the event at `debug_strings_event`.
    debug_strings: std.ArrayList(u8) = .empty,
    debug_strings_event: ?usize = null,

    pub fn push(r: *Run, e: Event) Allocator.Error!*Event {
        try r.list.append(r.arena, e);
        return &r.list.items[r.list.items.len - 1];
    }

    /// Gives the gathered debug strings to their event.
    pub fn flushDebugStrings(r: *Run) Allocator.Error!void {
        const i = r.debug_strings_event orelse return;
        r.list.items[i].string = try r.arena.dupe(u8, r.debug_strings.items);
        r.debug_strings_event = null;
        r.debug_strings.clearRetainingCapacity();
    }
};

pub fn run(d: *Demon, arena: Allocator, ctrls: demon.RunCtrls) Allocator.Error![]Event {
    var scratch_state = std.heap.ArenaAllocator.init(d.gpa);
    defer scratch_state.deinit();
    var r: Run = .{ .d = d, .arena = arena, .scratch = scratch_state.allocator(), .ctrls = ctrls };
    if (d.detach_processes.items.len != 0) {
        try detached(&r);
    } else if (!d.new_process_pending and !anyProcess(d)) {
        _ = try r.push(.{ .kind = .@"error", .error_kind = .not_attached });
    } else {
        try running(&r);
    }
    return r.list.toOwnedSlice(arena);
}

fn anyProcess(d: *Demon) bool {
    var it = d.processes();
    while (it.nextEntity()) |p| {
        if (p.kind == .process) return true;
    }
    return false;
}

fn processHandle(d: *Demon, h: Handle) ?HANDLE {
    const p = d.entities.fromHandle(h) orelse return null;
    return if (p.kind == .process) p.handle else null;
}

fn singleStepThread(r: *Run) ?*entity.Entity {
    if (r.ctrls.single_step_thread.isZero()) return null;
    const t = r.d.entities.fromHandle(r.ctrls.single_step_thread) orelse return null;
    if (t.kind != .thread or !context.supports(t.arch)) return null;
    return t;
}

fn running(r: *Run) Allocator.Error!void {
    const d = r.d;
    const ctrls = r.ctrls;

    if (singleStepThread(r)) |t| if (t.handle) |h| try context.setTrapFlag(d.gpa, h, t.arch, true);

    // each software trap's byte, then an int3 in its place
    const swap = try r.scratch.alloc(u8, ctrls.traps.len);
    for (ctrls.traps, swap) |t, *b| {
        b.* = 0xcc;
        if (t.flags != 0) continue;
        if (processHandle(d, t.process)) |h| _ = memory.read(h, t.vaddr, std.mem.asBytes(b));
    }
    for (ctrls.traps) |t| {
        if (t.flags != 0) continue;
        if (processHandle(d, t.process)) |h| _ = memory.write(h, t.vaddr, &.{0xcc});
    }

    // the flagged traps by process, each once, into debug registers
    for (ctrls.traps) |t| {
        if (t.flags == 0) continue;
        const task = for (r.flagged.items) |*f| {
            if (f.process.eql(t.process)) break f;
        } else blk: {
            try r.flagged.append(r.scratch, .{ .process = t.process });
            break :blk &r.flagged.items[r.flagged.items.len - 1];
        };
        const seen = for (task.traps.items) |x| {
            if (x.id == t.id) break true;
        } else false;
        if (!seen) try task.traps.append(r.scratch, t);
    }
    for (r.flagged.items) |task| try setDebugRegs(d, task);

    try gatherRunThreads(r);

    var priority_mode = !ctrls.priority_thread.isZero();
    const did_priority_mode = priority_mode;
    var do_resume = true;
    var ran: std.ArrayList(Handle) = .empty;
    const begin_ms = kernel32.GetTickCount64();
    r.keep_going = true;
    while (r.keep_going or r.pending_halt) {
        r.keep_going = false;

        // the priority thread alone first, then the others
        if (do_resume) {
            do_resume = false;
            for (r.run_threads.items) |th| {
                const is_priority = th.eql(ctrls.priority_thread);
                if ((priority_mode and !is_priority) or (!priority_mode and did_priority_mode and is_priority)) continue;
                const t = d.entities.fromHandle(th) orelse continue;
                // a count past 1 means the program suspended it itself
                _ = kernel32.ResumeThread(t.handle);
                try ran.append(r.scratch, th);
                if (priority_mode and is_priority) break;
            }
        }

        const give = d.exception_not_handled or d.exception_last_chance and ctrls.give_last_chance;
        const resume_code = if (give and !ctrls.ignore_previous_exception) foundation.DBG_EXCEPTION_NOT_HANDLED else foundation.DBG_CONTINUE;
        d.exception_not_handled = false;
        d.exception_last_chance = false;

        var evt: debug.DEBUG_EVENT = undefined;
        var evt_good = false;
        var resume_good = true;
        if (d.resume_needed) {
            d.resume_needed = false;
            resume_good = kernel32.ContinueDebugEvent(d.resume_pid, d.resume_tid, resume_code) != 0;
            d.resume_pid = 0;
            d.resume_tid = 0;
        }
        if (resume_good) {
            if (d.waiting_events.items.len != 0) {
                evt = d.waiting_events.orderedRemove(0);
                evt_good = true;
            } else evt_good = kernel32.WaitForDebugEvent(&evt, waitFor(ctrls.time_limit_ms, begin_ms, if (priority_mode) 30 else 100)) != 0;
            if (evt_good) {
                d.resume_needed = true;
                d.resume_pid = evt.dwProcessId;
                d.resume_tid = evt.dwThreadId;
            } else {
                r.keep_going = true;
            }
            if (priority_mode) {
                priority_mode = false;
                do_resume = true;
            }
        }
        if (evt_good) try events.handle(r, &evt);

        // nothing to report yet; and debug strings go out after a while
        if (!r.keep_going and r.list.items.len == 0 and r.debug_strings.items.len == 0) r.keep_going = true;
        if (kernel32.GetTickCount64() >= begin_ms + 100 and r.debug_strings.items.len != 0) r.keep_going = false;
        if (!evt_good and isOver(ctrls.time_limit_ms, begin_ms)) r.keep_going = false;
    }
    if (r.debug_strings.items.len != 0) try r.flushDebugStrings();

    // a thread gone fails here, as the reference notes, harmlessly
    for (ran.items) |th| {
        const t = d.entities.fromHandle(th) orelse continue;
        if (t.kind == .thread) _ = kernel32.SuspendThread(t.handle);
    }

    try gatherThreadNames(r);

    for (ctrls.traps, swap) |t, b| {
        if (t.flags != 0 or b == 0xcc) continue;
        if (processHandle(d, t.process)) |h| _ = memory.write(h, t.vaddr, &.{b});
    }
    for (r.flagged.items) |task| try clearDebugRegs(d, task);

    if (singleStepThread(r)) |t| if (t.handle) |h| try context.setTrapFlag(d.gpa, h, t.arch, false);
}

fn isOver(limit_ms: ?u64, begin_ms: u64) bool {
    return kernel32.GetTickCount64() >= begin_ms +| (limit_ms orelse return false);
}

/// How long to wait for the next event: `most`, or what is left of the limit.
fn waitFor(limit_ms: ?u64, begin_ms: u64, most: u32) u32 {
    const limit = limit_ms orelse return most;
    return @intCast(@min(most, begin_ms +| limit -| kernel32.GetTickCount64()));
}

/// The threads that run: all but those frozen by `ctrls`, or only the
/// single-stepped one, and always the halting one.
fn gatherRunThreads(r: *Run) Allocator.Error!void {
    const d = r.d;
    const ctrls = r.ctrls;
    var p_it = d.processes();
    while (p_it.nextEntity()) |process| {
        if (process.kind != .process) continue;
        const process_frozen = ctrls.run_entities_are_processes and contains(ctrls.run_entities, Store.handleOf(process));
        var t_it = process.children();
        while (t_it.nextEntity()) |thread| {
            if (thread.kind != .thread) continue;
            const th = Store.handleOf(thread);
            var frozen = false;
            if (!ctrls.single_step_thread.isZero()) {
                frozen = !th.eql(ctrls.single_step_thread);
            } else {
                frozen = if (ctrls.run_entities_are_processes) process_frozen else contains(ctrls.run_entities, th);
                if (ctrls.run_entities_are_unfrozen) frozen = !frozen;
            }
            if (thread.id == d.halter_tid.load(.acquire)) frozen = false;
            if (!frozen) try r.run_threads.append(r.scratch, th);
        }
    }
}

fn contains(list: []const Handle, h: Handle) bool {
    for (list) |x| {
        if (x.eql(h)) return true;
    }
    return false;
}

/// DR7's bits for trap `i` (of 0 to 3): enabled locally, with the
/// reference's bits 8 to 10 set and 14 and 15 cleared.
fn setTrapBits(regs: *context.DebugRegs, i: usize, t: Trap) void {
    regs.addrs[i] = t.vaddr;
    const shift: u6 = @intCast(i * 4);
    regs.dr7 |= (1 << 8) | (1 << 9) | (1 << 10);
    regs.dr7 |= @as(u64, 1) << @intCast(i * 2);
    regs.dr7 &= ~(@as(u64, 0xf) << (16 + shift));
    regs.dr7 &= ~@as(u64, (1 << 14) | (1 << 15));
    const F = demon.TrapFlags;
    const rw: u64 = switch (t.flags) {
        F.break_on_write, F.break_on_write | F.break_on_execute => 0b01,
        F.break_on_read, F.break_on_read | F.break_on_write, F.break_on_read | F.break_on_write | F.break_on_execute => 0b11,
        else => 0,
    };
    const len: u64 = switch (t.size) {
        2 => 0b01,
        4 => 0b11,
        8 => 0b10,
        else => 0,
    };
    regs.dr7 |= (rw | (len << 2)) << (16 + shift);
}

fn setDebugRegs(d: *Demon, task: FlaggedTask) Allocator.Error!void {
    const process = d.entities.fromHandle(task.process) orelse return;
    var it = process.children();
    while (it.nextEntity()) |t| {
        if (t.kind != .thread or !context.supports(t.arch)) continue;
        const h = t.handle orelse continue;
        var regs = try context.readDebugRegs(d.gpa, h) orelse continue;
        for (task.traps.items[0..@min(4, task.traps.items.len)], 0..) |trap, i| setTrapBits(&regs, i, trap);
        try context.writeDebugRegs(d.gpa, h, regs);
    }
}

/// Leaves nothing of the traps, where the reference clears DR7 alone.
fn clearDebugRegs(d: *Demon, task: FlaggedTask) Allocator.Error!void {
    const process = d.entities.fromHandle(task.process) orelse return;
    var it = process.children();
    while (it.nextEntity()) |t| {
        if (t.kind != .thread or !context.supports(t.arch)) continue;
        const h = t.handle orelse continue;
        try context.writeDebugRegs(d.gpa, h, .{});
    }
}

/// A `set_thread_name` event for each thread whose description changed,
/// each looked at once a second.
fn gatherThreadNames(r: *Run) Allocator.Error!void {
    const d = r.d;
    var p_it = d.processes();
    while (p_it.nextEntity()) |process| {
        if (process.kind != .process) continue;
        var t_it = process.children();
        while (t_it.nextEntity()) |thread| {
            if (thread.kind != .thread) continue;
            const now = kernel32.GetTickCount64();
            if (thread.last_name_hash != 0 and thread.name_gather_time_us / 1000 + 1000 > now) continue;
            const h = thread.handle orelse continue;
            const name = try memory.threadName(r.scratch, h);
            const hash = std.hash.Wyhash.hash(0, name);
            if (name.len != 0 and hash != thread.last_name_hash) {
                _ = try r.push(.{
                    .kind = .set_thread_name,
                    .process = Store.handleOf(process),
                    .thread = Store.handleOf(thread),
                    .string = try r.arena.dupe(u8, name),
                });
            }
            thread.name_gather_time_us = now * 1000;
            thread.last_name_hash = hash;
        }
    }
}

/// The ends of the processes `detach` let go.
fn detached(r: *Run) Allocator.Error!void {
    const d = r.d;
    for (d.detach_processes.items) |ph| {
        const process = d.entities.fromHandle(ph) orelse continue;
        var it = process.children();
        while (it.nextEntity()) |c| {
            if (c.kind == .thread) _ = try r.push(.{ .kind = .exit_thread, .process = ph, .thread = Store.handleOf(c) });
        }
        it = process.children();
        while (it.nextEntity()) |c| {
            if (c.kind == .module) _ = try r.push(.{ .kind = .unload_module, .process = ph, .module = Store.handleOf(c) });
        }
        _ = try r.push(.{ .kind = .exit_process, .process = ph });
        d.entities.release(process);
    }
    d.detach_processes.clearRetainingCapacity();
    d.updateHaltTarget();
}
