//! The client's side of one connection to a debug adapter (the Debug
//! Adapter Protocol, version 1.71): the bodies of the requests a client
//! makes, each with the next `seq`, and what each message of the
//! adapter's means, as an event. The transport is the caller's: a body is
//! framed as the Language Server Protocol frames it (`lsp.base`), on the
//! adapter's standard streams. The requests the adapter makes of the
//! client (`runInTerminal`, `startDebugging`) are refused here, as a
//! reply, since `initialize` says the client does neither.

const std = @import("std");
const messages = @import("messages.zig");
const types = @import("types.zig");
const events = @import("events.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Client = @This();

/// What a request of the client's asked.
pub const Asked = enum {
    initialize,
    launch,
    attach,
    set_breakpoints,
    set_function_breakpoints,
    configuration_done,
    @"continue",
    next,
    step_in,
    step_out,
    pause,
    threads,
    stack_trace,
    scopes,
    variables,
    evaluate,
    disassemble,
    read_memory,
    set_instruction_breakpoints,
    set_variable,
    set_expression,
    goto_targets,
    goto,
    restart_frame,
    step_in_targets,
    write_memory,
    terminate,
    disconnect,
};

/// What an answer gives, by what was asked.
pub const Result = union(enum) {
    /// Nothing more than that it was done.
    done,
    capabilities: types.Capabilities,
    breakpoints: []const types.Breakpoint,
    /// Whether every thread goes on (`continue`).
    continued: bool,
    threads: []const types.Thread,
    stack: types.Stack,
    scopes: []const types.Scope,
    variables: []const types.Variable,
    evaluated: types.Evaluated,
    instructions: []const types.Instruction,
    memory: types.Memory,
    /// What a variable or an expression set is now.
    set: types.ValueSet,
    goto_targets: []const types.GotoTarget,
    step_in_targets: []const types.StepInTarget,
    /// The bytes `writeMemory` wrote, where the adapter says how many.
    written: ?u64,
};

/// What a message of the adapter's means; its strings in the arena given
/// to `handle`.
pub const Event = union(enum) {
    /// Nothing for the caller: an event not known, or an answer to no
    /// request of this client's.
    none,
    /// A message to write back as it is.
    reply: []u8,
    /// Request `seq` answered.
    answered: struct { seq: i64, asked: Asked, result: Result },
    /// Request `seq` failed, or its answer could not be read.
    failed: struct { seq: i64, asked: Asked, message: []const u8 },
    event: events.Event,
};

/// How far a step goes.
pub const Granularity = enum { statement, line, instruction };

/// Who the client is, and the adapter it speaks to.
pub const Info = struct { client_id: []const u8, client_name: []const u8, adapter_id: []const u8 };

pub const SourceBreakpoint = struct {
    line: u64,
    column: ?u64 = null,
    condition: ?[]const u8 = null,
    hitCondition: ?[]const u8 = null,
    /// Said at a hit instead of a stop, each `{expression}` its value; for
    /// an adapter with `log_points`.
    logMessage: ?[]const u8 = null,
};

pub const FunctionBreakpoint = struct { name: []const u8, condition: ?[]const u8 = null, hitCondition: ?[]const u8 = null };

/// A breakpoint at the address `instructionReference`.
pub const InstructionBreakpoint = struct { instructionReference: []const u8, condition: ?[]const u8 = null, hitCondition: ?[]const u8 = null };

/// Where `evaluate`'s expression comes from.
pub const Context = enum { watch, repl, hover, clipboard, variables };

const Pending = struct { seq: i64, asked: Asked };

gpa: Allocator,
next_seq: i64 = 1,
pending: std.ArrayList(Pending) = .empty,

pub fn init(gpa: Allocator) Client {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Client) void {
    self.pending.deinit(self.gpa);
}

/// Whether a request of `asked` waits for its answer.
pub fn waits(self: *const Client, asked: Asked) bool {
    for (self.pending.items) |p| if (p.asked == asked) return true;
    return false;
}

/// The `seq` the next request takes.
pub fn nextSeq(self: *const Client) i64 {
    return self.next_seq;
}

fn ask(self: *Client, gpa: Allocator, asked: Asked, command: []const u8, arguments: anytype) Allocator.Error![]u8 {
    const seq = self.next_seq;
    const body = try messages.request(gpa, seq, command, arguments);
    errdefer gpa.free(body);
    try self.pending.append(self.gpa, .{ .seq = seq, .asked = asked });
    self.next_seq += 1;
    return body;
}

/// `initialize`'s body: lines and columns from 1, paths as paths,
/// variables' types and memory references wanted.
pub fn initialize(self: *Client, gpa: Allocator, info: Info) Allocator.Error![]u8 {
    return self.ask(gpa, .initialize, "initialize", .{
        .clientID = info.client_id,
        .clientName = info.client_name,
        .adapterID = info.adapter_id,
        .locale = "en-US",
        .linesStartAt1 = true,
        .columnsStartAt1 = true,
        .pathFormat = "path",
        .supportsVariableType = true,
        .supportsVariablePaging = false,
        .supportsRunInTerminalRequest = false,
        .supportsMemoryReferences = true,
        .supportsProgressReporting = false,
        .supportsInvalidatedEvent = false,
        .supportsMemoryEvent = false,
        .supportsArgsCanBeInterpretedByShell = false,
        .supportsStartDebuggingRequest = false,
        .supportsANSIStyling = false,
    });
}

/// `launch`'s body with the adapter's own `arguments`.
pub fn launch(self: *Client, gpa: Allocator, arguments: anytype) Allocator.Error![]u8 {
    return self.ask(gpa, .launch, "launch", arguments);
}

/// `attach`'s body with the adapter's own `arguments`.
pub fn attach(self: *Client, gpa: Allocator, arguments: anytype) Allocator.Error![]u8 {
    return self.ask(gpa, .attach, "attach", arguments);
}

/// `setBreakpoints`' body: every breakpoint of the file `path`.
pub fn setBreakpoints(self: *Client, gpa: Allocator, path: []const u8, bps: []const SourceBreakpoint) Allocator.Error![]u8 {
    return self.ask(gpa, .set_breakpoints, "setBreakpoints", .{ .source = .{ .path = path }, .breakpoints = bps });
}

/// `setFunctionBreakpoints`' body: every breakpoint on a function.
pub fn setFunctionBreakpoints(self: *Client, gpa: Allocator, bps: []const FunctionBreakpoint) Allocator.Error![]u8 {
    return self.ask(gpa, .set_function_breakpoints, "setFunctionBreakpoints", .{ .breakpoints = bps });
}

/// `setInstructionBreakpoints`' body: every breakpoint at an address.
pub fn setInstructionBreakpoints(self: *Client, gpa: Allocator, bps: []const InstructionBreakpoint) Allocator.Error![]u8 {
    return self.ask(gpa, .set_instruction_breakpoints, "setInstructionBreakpoints", .{ .breakpoints = bps });
}

pub fn configurationDone(self: *Client, gpa: Allocator) Allocator.Error![]u8 {
    return self.ask(gpa, .configuration_done, "configurationDone", null);
}

/// `continue`'s body: `thread` goes on, and the others unless
/// `single_thread`.
pub fn continueRun(self: *Client, gpa: Allocator, thread: i64, single_thread: bool) Allocator.Error![]u8 {
    return self.ask(gpa, .@"continue", "continue", .{ .threadId = thread, .singleThread = single_thread });
}

pub fn next(self: *Client, gpa: Allocator, thread: i64, granularity: Granularity) Allocator.Error![]u8 {
    return self.ask(gpa, .next, "next", .{ .threadId = thread, .granularity = granularity });
}

pub fn stepIn(self: *Client, gpa: Allocator, thread: i64, granularity: Granularity) Allocator.Error![]u8 {
    return self.ask(gpa, .step_in, "stepIn", .{ .threadId = thread, .granularity = granularity });
}

/// `stepIn`'s body for the call `target` of those `stepInTargets` gave.
pub fn stepInTarget(self: *Client, gpa: Allocator, thread: i64, target: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .step_in, "stepIn", .{ .threadId = thread, .targetId = target });
}

/// `stepInTargets`' body: the calls a step into can choose from in `frame`.
pub fn stepInTargets(self: *Client, gpa: Allocator, frame: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .step_in_targets, "stepInTargets", .{ .frameId = frame });
}

/// `restartFrame`'s body: `frame` is begun again.
pub fn restartFrame(self: *Client, gpa: Allocator, frame: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .restart_frame, "restartFrame", .{ .frameId = frame });
}

pub fn stepOut(self: *Client, gpa: Allocator, thread: i64, granularity: Granularity) Allocator.Error![]u8 {
    return self.ask(gpa, .step_out, "stepOut", .{ .threadId = thread, .granularity = granularity });
}

pub fn pause(self: *Client, gpa: Allocator, thread: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .pause, "pause", .{ .threadId = thread });
}

pub fn threads(self: *Client, gpa: Allocator) Allocator.Error![]u8 {
    return self.ask(gpa, .threads, "threads", null);
}

/// `stackTrace`'s body: `levels` frames from `start`; 0 levels for all.
pub fn stackTrace(self: *Client, gpa: Allocator, thread: i64, start: u32, levels: u32) Allocator.Error![]u8 {
    return self.ask(gpa, .stack_trace, "stackTrace", .{ .threadId = thread, .startFrame = start, .levels = levels });
}

pub fn scopes(self: *Client, gpa: Allocator, frame: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .scopes, "scopes", .{ .frameId = frame });
}

/// `variables`' body: the children of `reference`.
pub fn variables(self: *Client, gpa: Allocator, reference: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .variables, "variables", .{ .variablesReference = reference });
}

/// `evaluate`'s body: `expression` in `frame`, or globally for null.
pub fn evaluate(self: *Client, gpa: Allocator, expression: []const u8, frame: ?i64, context: Context) Allocator.Error![]u8 {
    return self.ask(gpa, .evaluate, "evaluate", .{ .expression = expression, .frameId = frame, .context = context });
}

/// `disassemble`'s body: `count` instructions from `instruction_offset`
/// instructions after the address `memory` names.
pub fn disassemble(self: *Client, gpa: Allocator, memory: []const u8, instruction_offset: i64, count: u32) Allocator.Error![]u8 {
    return self.ask(gpa, .disassemble, "disassemble", .{ .memoryReference = memory, .instructionOffset = instruction_offset, .instructionCount = count, .resolveSymbols = true });
}

/// `readMemory`'s body: `count` bytes from `offset` after `memory`.
pub fn readMemory(self: *Client, gpa: Allocator, memory: []const u8, offset: i64, count: u64) Allocator.Error![]u8 {
    return self.ask(gpa, .read_memory, "readMemory", .{ .memoryReference = memory, .offset = offset, .count = count });
}

/// `writeMemory`'s body: `data` at `offset` after `memory`, all of it or
/// nothing.
pub fn writeMemory(self: *Client, gpa: Allocator, memory: []const u8, offset: i64, data: []const u8) Allocator.Error![]u8 {
    const enc = std.base64.standard.Encoder;
    const text = try gpa.alloc(u8, enc.calcSize(data.len));
    defer gpa.free(text);
    return self.ask(gpa, .write_memory, "writeMemory", .{ .memoryReference = memory, .offset = offset, .allowPartial = false, .data = enc.encode(text, data) });
}

/// `setVariable`'s body: the child `name` of `reference` given `value`.
pub fn setVariable(self: *Client, gpa: Allocator, reference: i64, name: []const u8, value: []const u8) Allocator.Error![]u8 {
    return self.ask(gpa, .set_variable, "setVariable", .{ .variablesReference = reference, .name = name, .value = value });
}

/// `setExpression`'s body: what `expression` names in `frame` given `value`.
pub fn setExpression(self: *Client, gpa: Allocator, expression: []const u8, value: []const u8, frame: ?i64) Allocator.Error![]u8 {
    return self.ask(gpa, .set_expression, "setExpression", .{ .expression = expression, .value = value, .frameId = frame });
}

/// `gotoTargets`' body: the places a thread can go to at line `line` of
/// the file `path`.
pub fn gotoTargets(self: *Client, gpa: Allocator, path: []const u8, line: u64) Allocator.Error![]u8 {
    return self.ask(gpa, .goto_targets, "gotoTargets", .{ .source = .{ .path = path }, .line = line });
}

/// `goto`'s body: `thread` goes on from `target`, running nothing between.
pub fn goto(self: *Client, gpa: Allocator, thread: i64, target: i64) Allocator.Error![]u8 {
    return self.ask(gpa, .goto, "goto", .{ .threadId = thread, .targetId = target });
}

pub fn terminate(self: *Client, gpa: Allocator) Allocator.Error![]u8 {
    return self.ask(gpa, .terminate, "terminate", null);
}

/// `disconnect`'s body: the debuggee ends with it where `terminate_debuggee`.
pub fn disconnect(self: *Client, gpa: Allocator, terminate_debuggee: bool) Allocator.Error![]u8 {
    return self.ask(gpa, .disconnect, "disconnect", .{ .restart = false, .terminateDebuggee = terminate_debuggee });
}

/// What the message `body` means, its strings in `arena`.
pub fn handle(self: *Client, arena: Allocator, body: []const u8) Allocator.Error!Event {
    const msg = messages.parse(arena, body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson, error.NotAMessage => return .none,
    };
    switch (msg) {
        .response => |r| {
            const p = for (self.pending.items, 0..) |p, i| {
                if (p.seq == r.request_seq) break self.pending.orderedRemove(i);
            } else return .none;
            if (!r.success) return .{ .failed = .{ .seq = p.seq, .asked = p.asked, .message = failure(r.message, r.body) } };
            const result = answer(arena, p.asked, r.body) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadParams => return .{ .failed = .{ .seq = p.seq, .asked = p.asked, .message = "The adapter's answer could not be read." } },
            };
            return .{ .answered = .{ .seq = p.seq, .asked = p.asked, .result = result } };
        },
        .event => |e| {
            // an event that cannot be read is passed over, as it wants no answer
            const ev = events.read(arena, e.event, e.body) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadParams => return .none,
            } orelse return .none;
            return .{ .event = ev };
        },
        .request => |r| {
            const seq = self.next_seq;
            self.next_seq += 1;
            return .{ .reply = try messages.errorResponse(arena, seq, r.seq, r.command, "Not supported by this client.") };
        },
    }
}

/// Why a request failed: the error's text, else the response's message.
fn failure(message: ?[]const u8, body: ?Value) []const u8 {
    if (types.optString(types.get(body, "error"), "format")) |f| return f;
    return message orelse "The request failed.";
}

fn answer(arena: Allocator, asked: Asked, body: ?Value) types.ReadError!Result {
    return switch (asked) {
        .initialize => .{ .capabilities = types.capabilities(body) },
        .set_breakpoints, .set_function_breakpoints, .set_instruction_breakpoints => .{ .breakpoints = try types.breakpoints(arena, body) },
        .@"continue" => .{ .continued = if (types.get(body, "allThreadsContinued")) |b| b != .bool or b.bool else true },
        .threads => .{ .threads = try types.threads(arena, body) },
        .stack_trace => .{ .stack = try types.stackTrace(arena, body) },
        .scopes => .{ .scopes = try types.scopes(arena, body) },
        .variables => .{ .variables = try types.variables(arena, body) },
        .evaluate => .{ .evaluated = try types.evaluated(body) },
        .disassemble => .{ .instructions = try types.instructions(arena, body) },
        .read_memory => .{ .memory = try types.memory(arena, body) },
        .set_variable, .set_expression => .{ .set = try types.valueSet(body) },
        .goto_targets => .{ .goto_targets = try types.gotoTargets(arena, body) },
        .step_in_targets => .{ .step_in_targets = try types.stepInTargets(arena, body) },
        .write_memory => .{ .written = types.bytesWritten(body) },
        .launch, .attach, .configuration_done, .next, .step_in, .step_out, .pause, .goto, .restart_frame, .terminate, .disconnect => .done,
    };
}

test {
    _ = @import("_test/Client.zig");
}
