//! The demon on a program built for these tests (`debuggee.zig`): started
//! without a window in a job that ends it when closed, watched by a thread
//! that ends the job after `deadline_ms`, and drained of its events at the
//! end, so that nothing is left running.

const std = @import("std");
const win32 = @import("win32");
const debuggee = @import("rstd_demon_debuggee");
const demon = @import("../../../../demon/__root__.zig");
const arch = @import("../../../../arch/__root__.zig");
const Demon = @import("../Demon.zig");
const job_mod = @import("../../job.zig");

const testing = std.testing;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const Event = demon.Event;

/// How long a test may run before the watchdog ends its program.
const deadline_ms = 30_000;

pub const Harness = struct {
    d: Demon,
    job: job_mod.Job,
    arena_state: std.heap.ArenaAllocator,
    stop: HANDLE,
    watchdog: std.Thread,
    timed_out: std.atomic.Value(bool) = .init(false),
    process: demon.Handle = .zero,
    main_thread: demon.Handle = .zero,

    pub fn init(h: *Harness) !void {
        const gpa = testing.allocator;
        h.* = .{
            .d = try Demon.init(gpa),
            .job = undefined,
            .arena_state = .init(gpa),
            .stop = undefined,
            .watchdog = undefined,
        };
        errdefer h.d.deinit();
        h.d.ctrlBegin();
        h.job = try .create();
        errdefer h.job.close();
        h.stop = kernel32.CreateEventW(null, 1, 0, null) orelse return error.NoEvent;
        errdefer _ = kernel32.CloseHandle(h.stop);
        h.watchdog = try std.Thread.spawn(.{}, watch, .{h});
    }

    fn watch(h: *Harness) void {
        if (kernel32.WaitForSingleObject(h.stop, deadline_ms) == .WAIT_TIMEOUT) {
            h.timed_out.store(true, .release);
            h.job.terminate(0xdead);
        }
    }

    pub fn launch(h: *Harness, mode: []const u8) !void {
        _ = try h.d.launch(.{
            .cmd_line = &.{ debuggee.path, mode },
            .path = "",
            .no_window = true,
            .job = h.job.handle,
        });
    }

    /// Ends the program if it still runs, and takes its last events.
    pub fn deinit(h: *Harness) void {
        _ = kernel32.SetEvent(h.stop);
        h.watchdog.join();
        h.job.terminate(1);
        for (0..1000) |_| {
            const evs = h.d.run(h.arena_state.allocator(), .{}) catch break;
            if (evs.len != 0 and evs[0].kind == .@"error") break;
        }
        h.job.close();
        _ = kernel32.CloseHandle(h.stop);
        h.d.deinit();
        h.arena_state.deinit();
    }

    fn note(h: *Harness, e: Event) void {
        if (e.kind == .create_process and h.process.isZero()) h.process = e.process;
        if (e.kind == .create_thread and h.main_thread.isZero()) h.main_thread = e.thread;
    }

    /// Runs until an event of `kind`; the events before it go to `seen`.
    pub fn runUntil(h: *Harness, ctrls: demon.RunCtrls, kind: demon.EventKind, seen: ?*std.ArrayList(Event)) !Event {
        const arena = h.arena_state.allocator();
        for (0..10_000) |_| {
            const evs = try h.d.run(arena, ctrls);
            for (evs) |e| {
                h.note(e);
                if (e.kind == kind) return e;
                if (seen) |s| try s.append(arena, e);
                if (e.kind == .exit_process or e.kind == .@"error") {
                    if (h.timed_out.load(.acquire)) std.debug.print("demon test: the watchdog ended the program after {d} ms\n", .{deadline_ms});
                    std.debug.print("demon test: waited for {t}, got {t}\n", .{ kind, e.kind });
                    return error.ProgramEnded;
                }
            }
        }
        return error.TooManyRuns;
    }
};

test "demon: a program's first events, its main module, and its exit" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("exit");
    var seen: std.ArrayList(Event) = .empty;
    const exit = try h.runUntil(.{}, .exit_process, &seen);
    try testing.expectEqual(@as(u32, 7), exit.code);
    try testing.expect(seen.items.len >= 4);
    try testing.expectEqual(demon.EventKind.create_process, seen.items[0].kind);
    try testing.expectEqual(arch.Arch.x64, seen.items[0].arch);
    try testing.expectEqual(demon.EventKind.create_thread, seen.items[1].kind);
    try testing.expect(seen.items[1].stack_pointer != 0);
    const main = seen.items[2];
    try testing.expectEqual(demon.EventKind.load_module, main.kind);
    try testing.expect(std.ascii.endsWithIgnoreCase(main.string, "demon-debuggee.exe"));
    try testing.expect(main.thread.eql(seen.items[1].thread) and !main.thread.isZero());
    // zwanzig-disable-next-line optional-unwrap -- load_module events carry their module's info
    const info = main.module_info.?;
    try testing.expectEqual(arch.Arch.x64, info.arch);
    try testing.expect(info.vsize != 0 and info.entry_point_voff != 0 and info.entry_point_voff < info.vsize);
    try testing.expect(info.pe_intel_pdatas_vaddr_range.len() != 0);
    var handshakes: usize = 0;
    for (seen.items) |e| {
        if (e.kind == .handshake_complete) handshakes += 1;
        if (e.kind == .load_module) try testing.expect(!e.thread.isZero());
        // the process's end has them all go
        if (e.kind == .unload_module and e.module.eql(main.module)) try testing.expect(e.thread.isZero());
    }
    try testing.expectEqual(@as(usize, 1), handshakes);
}

test "demon: the programs one starts are debugged too, of 64 and of 32 bits" {
    for ([_][]const u8{ debuggee.path, debuggee.path_x86 }) |program| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        const quoted = try h.arena_state.allocator().print("\"{s}\"", .{program});
        _ = try h.d.launch(.{
            .cmd_line = &.{ debuggee.path, quoted, "start" },
            .path = "",
            .no_window = true,
            .debug_subprocesses = true,
            .job = h.job.handle,
        });
        var seen: std.ArrayList(Event) = .empty;
        const child = try h.runUntil(.{}, .exit_process, &seen);
        try testing.expectEqual(@as(u32, 7), child.code);
        try testing.expect(!child.process.eql(h.process));
        const exit = try h.runUntil(.{}, .exit_process, &seen);
        try testing.expect(exit.process.eql(h.process));
        try testing.expectEqual(@as(u32, 17), exit.code);
        var created: usize = 0;
        for (seen.items) |e| created += @intFromBool(e.kind == .create_process);
        try testing.expectEqual(2, created);
    }
}

test "demon: a program in a job of its own inside another, which ends it alone" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const own: job_mod.Job = try .create();
    defer own.close();
    _ = try h.d.launch(.{
        .cmd_line = &.{ debuggee.path, "exit" },
        .path = "",
        .no_window = true,
        .job = h.job.handle,
        .inner_job = own.handle,
    });
    _ = try h.runUntil(.{}, .load_module, null);
    own.terminate(5);
    const exit = try h.runUntil(.{}, .exit_process, null);
    try testing.expectEqual(@as(u32, 5), exit.code);
}

test "demon: a trap at the entry point, then a single step" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("exit");
    const main = try h.runUntil(.{}, .load_module, null);
    // zwanzig-disable-next-line optional-unwrap -- load_module events carry their module's info
    const entry = main.address + main.module_info.?.entry_point_voff;
    _ = try h.runUntil(.{}, .handshake_complete, null);

    const traps = [_]demon.Trap{.{ .process = h.process, .vaddr = entry, .id = 11 }};
    const hit = try h.runUntil(.{ .traps = &traps }, .breakpoint, null);
    try testing.expectEqual(entry, hit.instruction_pointer);
    try testing.expectEqual(@as(u64, 11), hit.user_data);
    try testing.expect(hit.thread.eql(h.main_thread));
    var regs: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(hit.thread, &regs));
    try testing.expectEqual(entry, regs.rip);
    // the trap's byte is back
    var byte: [1]u8 = undefined;
    try testing.expectEqual(@as(u64, 1), h.d.read(h.process, entry, &byte));
    try testing.expect(byte[0] != 0xcc);

    const step = try h.runUntil(.{ .single_step_thread = hit.thread }, .single_step, null);
    try testing.expect(step.thread.eql(hit.thread));
    try testing.expect(try h.d.readRegs(hit.thread, &regs));
    try testing.expect(regs.rip != entry);
    try testing.expectEqual(@as(u64, 0), regs.rflags & arch.x64.RFlag.trap);

    try testing.expect(h.d.kill(h.process, 9));
    const exit = try h.runUntil(.{}, .exit_process, null);
    try testing.expectEqual(@as(u32, 9), exit.code);
}

test "demon: a hardware breakpoint leaves nothing in the debug registers" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("exit");
    const main = try h.runUntil(.{}, .load_module, null);
    // zwanzig-disable-next-line optional-unwrap -- load_module events carry their module's info
    const entry = main.address + main.module_info.?.entry_point_voff;
    _ = try h.runUntil(.{}, .handshake_complete, null);
    // Windows resets the first thread's debug registers on its way to the entry point
    const at_entry = [_]demon.Trap{.{ .process = h.process, .vaddr = entry, .id = 11 }};
    const start = try h.runUntil(.{ .traps = &at_entry }, .breakpoint, null);
    var regs: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(start.thread, &regs));
    const traps = [_]demon.Trap{.{ .process = h.process, .vaddr = regs.rsp - 8, .id = 12, .flags = demon.TrapFlags.break_on_write, .size = 8 }};
    const hit = try h.runUntil(.{ .traps = &traps }, .breakpoint, null);
    try testing.expectEqual(@as(u64, 12), hit.user_data);
    try testing.expect(try h.d.readRegs(hit.thread, &regs));
    for ([_]u64{ regs.dr0, regs.dr1, regs.dr2, regs.dr3, regs.dr7, regs.dr6 & 0xf }) |v| try testing.expectEqual(@as(u64, 0), v);
}

fn readFromOtherThread(d: *Demon, process: demon.Handle, vaddr: u64, got: *u64) void {
    var v: [4]u8 = undefined;
    got.* = d.read(process, vaddr, &v);
}

test "demon: a program's memory read and written, and kept from other threads during a run" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("poke");
    const said = try h.runUntil(.{}, .debug_string, null);
    const prefix = "rstd-demon-poke ";
    try testing.expect(std.mem.startsWith(u8, said.string, prefix));
    const vaddr = try std.fmt.parseInt(u64, said.string[prefix.len..], 16);

    var v: u32 = 1;
    try testing.expectEqual(@as(u64, 4), h.d.read(h.process, vaddr, std.mem.asBytes(&v)));
    const pages = h.d.nextReadable(h.process, vaddr) orelse return error.TestUnexpectedResult;
    try testing.expect(pages.min == vaddr and pages.max >= vaddr + 4);
    // the first pages of a process are never there
    try testing.expect((h.d.nextReadable(h.process, 0) orelse return error.TestUnexpectedResult).min >= 0x10000);
    try testing.expectEqual(@as(u32, 0), v);

    // another thread reads between runs, and not during one
    var got: u64 = 0;
    var t = try std.Thread.spawn(.{}, readFromOtherThread, .{ &h.d, h.process, vaddr, &got });
    t.join();
    try testing.expectEqual(@as(u64, 4), got);
    h.d.exclusiveAccessBegin();
    t = try std.Thread.spawn(.{}, readFromOtherThread, .{ &h.d, h.process, vaddr, &got });
    t.join();
    h.d.exclusiveAccessEnd();
    try testing.expectEqual(@as(u64, 0), got);

    v = 42;
    try testing.expect(h.d.write(h.process, vaddr, std.mem.asBytes(&v)));
    v = 0;
    _ = h.d.read(h.process, vaddr, std.mem.asBytes(&v));
    try testing.expectEqual(@as(u32, 42), v);
    const exit = try h.runUntil(.{}, .exit_process, null);
    try testing.expectEqual(@as(u32, 42), exit.code);
}

test "demon: each debug string an event of its own, where that is asked for" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("say");
    for ([_][]const u8{ "one", "two", "three" }) |want| {
        const said = try h.runUntil(.{ .debug_strings_apart = true }, .debug_string, null);
        try testing.expectEqualStrings(want, said.string);
    }
    try testing.expectEqual(@as(u32, 5), (try h.runUntil(.{}, .exit_process, null)).code);
}

test "demon: an exception a program did not handle lets it go on, or ends it where it is given again" {
    for ([_]bool{ false, true }, [_]u32{ 9, 0xe0001234 }) |give, code| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        try h.launch("raise");
        const first = try h.runUntil(.{}, .exception, null);
        try testing.expect(!first.exception_repeated);
        const last = try h.runUntil(.{}, .exception, null);
        try testing.expect(last.exception_repeated);
        try testing.expectEqual(code, (try h.runUntil(.{ .give_last_chance = give }, .exit_process, null)).code);
    }
}

test "demon: a run ends at its limit in time with nothing to report" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("loop");
    _ = try h.runUntil(.{}, .handshake_complete, null);
    // the loader's own events come first
    const begin = kernel32.GetTickCount64();
    for (0..100) |_| {
        const evs = try h.d.run(h.arena_state.allocator(), .{ .time_limit_ms = 250 });
        if (evs.len == 0) break;
    } else return error.TestUnexpectedResult;
    try testing.expect(kernel32.GetTickCount64() >= begin + 250);
    // it is stopped, and goes on to its end
    const pages = h.d.nextReadable(h.process, 0);
    try testing.expect(pages != null);
    try testing.expectEqual(@as(u32, 3), (try h.runUntil(.{}, .exit_process, null)).code);
}

fn haltFromOtherThread(d: *Demon, ok: *bool) void {
    ok.* = d.halt(5, 6);
}

test "demon: a halt from another thread stops a running program" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("loop");
    _ = try h.runUntil(.{}, .handshake_complete, null);
    var ok = false;
    const t = try std.Thread.spawn(.{}, haltFromOtherThread, .{ &h.d, &ok });
    t.join();
    try testing.expect(ok);
    // a second halt waits for the first
    try testing.expect(!h.d.halt(0, 0));
    _ = try h.runUntil(.{}, .halt, null);
    try testing.expect(h.d.halter_tid.load(.acquire) == 0);

    try testing.expect(h.d.kill(h.process, 9));
    const exit = try h.runUntil(.{}, .exit_process, null);
    try testing.expectEqual(@as(u32, 9), exit.code);
}

test "demon: a run ends with a process whose halting thread was its last" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("loop");
    _ = try h.runUntil(.{}, .handshake_complete, null);
    // the halting thread ends the process: the others go first, then it
    const module = kernel32.GetModuleHandleA("kernel32.dll") orelse return error.NoModule;
    const exit_process = kernel32.GetProcAddress(module, "ExitProcess") orelse return error.NoProcedure;
    var code: [12]u8 = .{ 0x48, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xe0 };
    std.mem.writeInt(u64, code[2..10], @intFromPtr(exit_process), .little);
    const target = h.d.halt_target orelse return error.NoTarget;
    try testing.expect(h.d.write(h.process, target.injection_address, &code));
    try testing.expect(h.d.halt(0, 0));
    const exit = try h.runUntil(.{}, .exit_process, null);
    try testing.expectEqual(@as(u32, 0), exit.code);
    try testing.expect(!h.d.isHalting(h.process));
}

test "demon: a run with no program says so" {
    var d = try Demon.init(testing.allocator);
    defer d.deinit();
    d.ctrlBegin();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const evs = try d.run(arena.allocator(), .{});
    try testing.expectEqual(@as(usize, 1), evs.len);
    try testing.expectEqual(demon.ErrorKind.not_attached, evs[0].error_kind);
}
