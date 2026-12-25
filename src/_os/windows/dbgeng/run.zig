//! Running the engine's program: going on, stepping, breaking in, and why
//! it stopped. Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const wide = @import("wide.zig");
const wow64 = @import("wow64.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

pub const Resume = union(enum) {
    go,
    /// To the next line, or instruction, of the function or its caller.
    over: Unit,
    /// Also into a function called. By lines, one without lines is left
    /// again.
    into: Unit,
    /// To the caller, after its call.
    out,
};

pub const Unit = enum { line, instruction };

pub const Exception = struct {
    code: u32,
    /// Where it was raised.
    address: u64,
    thread: u32,
    /// The program's handlers have not seen it.
    first_chance: bool,
    /// The engine's words for it.
    description: []const u8,
};

/// Why a wait ended; each thread is the engine's.
pub const Stop = union(enum) {
    /// It did not stop: the time is up.
    running,
    breakpoint: struct { id: u32, thread: u32 },
    step: u32,
    exception: Exception,
    /// A break instruction of the program's own (`DebugBreak`, `int 3`).
    trap: u32,
    /// `interrupt`: the thread stopped last, where it still is.
    pause: u32,
    exited: u32,
};

pub const State = struct {
    running: bool = false,
    how: Resume = .go,
    /// The thread that was last stopped, or let go on.
    thread: u32 = 0,
    /// Leaving a function without lines that a step went into.
    leaving: bool = false,
    /// How often this step has done so.
    left: u32 = 0,
    interrupted: bool = false,
    /// The thread Windows breaks in with may still come, as the program
    /// stopped by itself after `interrupt`.
    break_in_waits: bool = false,
    /// Where a step out ends, once back in the caller's frame.
    way_out: ?WayOut = null,
    /// The step went on from a breakpoint on its way, which the engine then
    /// ends in the middle of a line.
    diverted: bool = false,
};

const WayOut = struct { breakpoint: u32, thread: u32, stack_offset: u64 };

const code_breakpoint: u32 = 0x80000003;
const code_single_step: u32 = 0x80000004;
/// A 32-bit program's on 64-bit Windows.
const code_wow64_breakpoint: u32 = 0x4000001f;
const code_wow64_single_step: u32 = 0x4000001e;

/// How often a step leaves functions without lines before it stops in one.
const max_left = 64;

/// Lets the program go on, `thread` first where given.
pub fn go(e: *Engine, how: Resume, thread: ?u32) Error!void {
    if (thread) |t| {
        try useThread(e, t);
        e.state.thread = t;
    }
    e.state.how = how;
    e.state.diverted = false;
    forgetWayOut(e);
    e.state.left = 0;
    e.state.leaving = false;
    try start(e, how);
}

fn start(e: *Engine, asked: Resume) Error!void {
    var thread: u32 = 0;
    try e.check(e.system.GetCurrentThreadId(&thread));
    const how: Resume = switch (asked) {
        .over, .into => if (try wow64.isOutside(e, thread)) .out else asked,
        .go, .out => asked,
    };
    if (how == .out) try putWayOut(e);
    e.forgetStop();
    const unit: Unit = switch (how) {
        .over, .into => |u| u,
        .go, .out => .line,
    };
    _ = e.control.SetCodeLevel(if (unit == .line) dbg.DEBUG_LEVEL_SOURCE else dbg.DEBUG_LEVEL_ASSEMBLY);
    try e.check(switch (how) {
        .go, .out => e.control.SetExecutionStatus(dbg.DEBUG_STATUS_GO),
        .over => e.control.SetExecutionStatus(dbg.DEBUG_STATUS_STEP_OVER),
        .into => e.control.SetExecutionStatus(dbg.DEBUG_STATUS_STEP_INTO),
    });
    e.state.running = true;
}

/// The engine's own way out, `gu`, does not outlast a breakpoint on it.
fn putWayOut(e: *Engine) Error!void {
    var thread: u32 = 0;
    try e.check(e.system.GetCurrentThreadId(&thread));
    const frames = try e.stack(thread);
    if (frames.len < 2) return;
    const caller = frames[1];
    const bp = try e.breakAtAddress(caller.instruction, .stays);
    e.state.way_out = .{ .breakpoint = bp.id, .thread = thread, .stack_offset = caller.stack_offset };
}

fn forgetWayOut(e: *Engine) void {
    if (e.state.way_out) |w| e.removeBreakpoint(w.breakpoint);
    e.state.way_out = null;
}

/// Goes on from a breakpoint that is not to stop, a step still a step.
pub fn goOn(e: *Engine) Error!void {
    e.forgetStop();
    e.state.diverted = true;
    try e.check(e.control.ExecuteWide(dbg.DEBUG_OUTCTL_IGNORE, L("gc"), dbg.DEBUG_EXECUTE_NOT_LOGGED));
    e.state.running = true;
}

/// Breaks into the running program: `wait` gives the stop. Nothing while it
/// is stopped.
pub fn interrupt(e: *Engine) void {
    if (!e.state.running or e.state.interrupted) return;
    // the engine's own `SetInterrupt` is lost outside a wait
    e.state.interrupted = kernel32.DebugBreakProcess(e.process) != 0;
}

/// Waits `ms` for the program to stop; a stop's text is in `a`.
pub fn wait(e: *Engine, a: Allocator, ms: u32) Error!Stop {
    const s_false: u32 = 1;
    if (@as(u32, @bitCast(e.control.WaitForEvent(0, ms))) == s_false) return .running;
    e.state.running = false;
    var event: Event = .{};
    event.read(e);
    if (event.ended(e)) return .{ .exited = exitCode(e, &event) };
    selectMachine(e);
    var thread: u32 = 0;
    _ = e.system.GetCurrentThreadId(&thread);

    if (event.kind == dbg.DEBUG_EVENT_BREAKPOINT) {
        const id = event.int(u32, 0);
        const w = e.state.way_out orelse return breakpointStop(e, id, thread);
        if (w.breakpoint != id) return breakpointStop(e, id, thread);
        // of another thread, or of a call further in
        const frames = try e.stack(thread);
        if (thread != w.thread or frames.len == 0 or frames[0].stack_offset < w.stack_offset) {
            try goOn(e);
            return .running;
        }
        forgetWayOut(e);
    }
    const code = if (event.kind == dbg.DEBUG_EVENT_EXCEPTION) event.int(u32, 0) else 0;
    switch (code) {
        0 => {},
        code_breakpoint, code_wow64_breakpoint => {
            const address = event.int(u64, 16);
            if (isBreakIn(e, address)) {
                if (e.state.interrupted) {
                    e.state.interrupted = false;
                    e.state.break_in_waits = false;
                    return .{ .pause = aliveOr(e, thread) };
                }
                if (e.state.break_in_waits) {
                    // the stop it was for was another's: on as before
                    e.state.break_in_waits = false;
                    if (e.threadIsThere(e.state.thread)) useThread(e, e.state.thread) catch {};
                    try start(e, e.state.how);
                    return .running;
                }
            }
            stopped(e, thread);
            return .{ .trap = thread };
        },
        // a step's own
        code_single_step, code_wow64_single_step => {},
        else => {
            stopped(e, thread);
            return .{ .exception = .{
                .code = code,
                .address = event.int(u64, 16),
                .thread = thread,
                .first_chance = event.int(u32, exception_record_size) != 0,
                .description = try wide.written(a, &event.description, event.description_size),
            } };
        },
    }
    if (try stepsOn(e, thread)) return .running;
    // an interrupt that ended a step otherwise
    if (e.state.interrupted and e.state.how == .go) {
        e.state.interrupted = false;
        return .{ .pause = aliveOr(e, thread) };
    }
    stopped(e, thread);
    return .{ .step = thread };
}

fn breakpointStop(e: *Engine, id: u32, thread: u32) Stop {
    stopped(e, thread);
    return .{ .breakpoint = .{ .id = id, .thread = thread } };
}

/// `EXCEPTION_RECORD64`, after which `FirstChance` is.
const exception_record_size = @sizeOf(win32.system.diagnostics.debug.EXCEPTION_RECORD64);

const Event = struct {
    kind: u32 = 0,
    status: u32 = 0,
    extra: [256]u8 align(8) = @splat(0),
    extra_size: u32 = 0,
    description: [512:0]u16 = undefined,
    description_size: u32 = 0,

    fn read(ev: *Event, e: *Engine) void {
        _ = e.control.GetExecutionStatus(&ev.status);
        var process: u32 = 0;
        var thread: u32 = 0;
        _ = e.control.GetLastEventInformationWide(&ev.kind, &process, &thread, &ev.extra, ev.extra.len, &ev.extra_size, &ev.description, ev.description.len, &ev.description_size);
    }

    fn int(ev: *const Event, comptime T: type, at: usize) T {
        return std.mem.readInt(T, ev.extra[at..][0..@sizeOf(T)], .little);
    }

    fn ended(ev: *const Event, _: *Engine) bool {
        return ev.status == dbg.DEBUG_STATUS_NO_DEBUGGEE or ev.kind == dbg.DEBUG_EVENT_EXIT_PROCESS;
    }
};

fn exitCode(e: *Engine, event: *const Event) u32 {
    if (event.kind == dbg.DEBUG_EVENT_EXIT_PROCESS and event.extra_size >= 4) return event.int(u32, 0);
    var code: u32 = 0;
    if (e.own_handle) |h| _ = kernel32.GetExitCodeProcess(h, &code);
    return code;
}

fn stopped(e: *Engine, thread: u32) void {
    e.state.thread = thread;
    if (e.state.interrupted) e.state.break_in_waits = true;
    e.state.interrupted = false;
}

/// The thread stopped last, or `thread` where it has ended.
fn aliveOr(e: *Engine, thread: u32) u32 {
    if (!e.threadIsThere(e.state.thread)) return thread;
    useThread(e, e.state.thread) catch {};
    return e.state.thread;
}

/// Whether `address` is where the thread Windows breaks in with stops.
fn isBreakIn(e: *Engine, address: u64) bool {
    var name: [64:0]u16 = undefined;
    var size: u32 = 0;
    var displacement: u64 = 0;
    if (!ok(e.symbols.GetNameByOffsetWide(address, &name, name.len, &size, &displacement)) or displacement != 0) return false;
    return std.mem.endsWith(u16, name[0..@min(size -| 1, name.len)], L("!DbgBreakPoint"));
}

/// A step by lines into a function without lines leaves it and goes on:
/// true where it does.
fn stepsOn(e: *Engine, thread: u32) Error!bool {
    if (e.state.interrupted) return false;
    const into = switch (e.state.how) {
        .go, .out => return false,
        .over, .into => |unit| if (unit == .line) e.state.how == .into else return false,
    };
    if (e.state.diverted and try insideLine(e, thread)) {
        e.state.diverted = false;
        try start(e, e.state.how);
        return true;
    }
    if (!into) return false;
    if (e.state.leaving) {
        e.state.leaving = false;
        // the call may have been the last of its line
        if (!try insideLine(e, thread)) return false;
        try start(e, e.state.how);
        return true;
    }
    if (e.state.left == max_left) return false;
    const frames = try e.stack(thread);
    if (frames.len < 2 or frames[0].file != null) return false;
    // the caller has lines, or there is nowhere to step to
    if (frames[1].file == null) return false;
    e.state.left += 1;
    e.state.leaving = true;
    try start(e, .out);
    return true;
}

fn insideLine(e: *Engine, thread: u32) Error!bool {
    const frames = try e.stack(thread);
    if (frames.len == 0 or frames[0].file == null) return false;
    return !e.startsLine(frames[0].instruction);
}

/// The engine takes each stop to be of the processor's own code; a 32-bit
/// program's frames and registers are to be shown.
pub fn selectMachine(e: *Engine) void {
    if (e.wow64) _ = e.control.SetEffectiveProcessorType(@backingInt(win32.system.system_information.IMAGE_FILE_MACHINE_I386));
}

/// Makes `thread` the one looked at. The engine then takes the processor's
/// own code again.
pub fn useThread(e: *Engine, thread: u32) Error!void {
    try e.check(e.system.SetCurrentThreadId(thread));
    selectMachine(e);
}

/// Runs the program to the first of its breaks that `code` names, for
/// `limit` milliseconds at most; false where it did not come.
pub fn toBreak(e: *Engine, limit: u32) Error!bool {
    try e.check(e.control.SetExecutionStatus(dbg.DEBUG_STATUS_GO));
    if (@as(u32, @bitCast(e.control.WaitForEvent(0, limit))) != 0) return false;
    var event: Event = .{};
    event.read(e);
    return event.kind == dbg.DEBUG_EVENT_EXCEPTION and event.int(u32, 0) == code_wow64_breakpoint;
}

/// Ends the program: `wait` gives its exit.
pub fn terminate(e: *Engine) void {
    _ = e.client.TerminateProcesses();
}

/// Lets the program go, its breakpoints taken out.
pub fn detach(e: *Engine) void {
    _ = e.client.DetachProcesses();
}

/// Has `thread` go on from `address`.
pub fn setInstruction(e: *Engine, thread: u32, address: u64) Error!void {
    if (try wow64.isOutside(e, thread)) return error.EngineFailed;
    try useThread(e, thread);
    const name = switch (e.machine) {
        .x86 => L("eip"),
        .x64 => L("rip"),
        .arm64 => L("pc"),
    };
    var index: u32 = 0;
    try e.check(e.registers.GetIndexByNameWide(name, &index));
    var value = std.mem.zeroes(dbg.DEBUG_VALUE);
    value.Type = dbg.DEBUG_VALUE_INT64;
    value.Anonymous.Anonymous.I64 = address;
    try e.check(e.registers.SetValue(index, &value));
    e.forgetStop();
}

/// Whether the program stops as it throws a C++ exception, Microsoft's or
/// GCC's, even one it catches.
pub fn breakOnThrow(e: *Engine, on: bool) void {
    for ([_][*:0]const u16{ if (on) L("sxe eh") else L("sxd eh"), if (on) L("sxe 20474343") else L("sxd 20474343") }) |command| {
        _ = e.control.ExecuteWide(dbg.DEBUG_OUTCTL_IGNORE, command, dbg.DEBUG_EXECUTE_NOT_LOGGED);
    }
}

/// The engine's words for the last event, in `a`.
pub fn eventText(e: *Engine, a: Allocator) Allocator.Error![]const u8 {
    var event: Event = .{};
    event.read(e);
    return wide.written(a, &event.description, event.description_size);
}
