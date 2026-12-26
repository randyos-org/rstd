//! The Debug Adapter Protocol's types a client reads from an adapter's
//! responses (version 1.71): its capabilities, threads, stack frames,
//! scopes, variables, breakpoints, modules, disassembled instructions,
//! memory and evaluations. Lines and columns are 1-based, as the client
//! asks in `initialize`. What the protocol does not require may be
//! missing; members not known, and values of a string enumeration not
//! known, are passed over. Strings read point into the parsed message.

const std = @import("std");
const lsp_types = @import("../lsp/types.zig");
const jsonrpc = @import("../lsp/jsonrpc.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const ReadError = lsp_types.ReadError;

pub const get = lsp_types.get;
pub const optString = lsp_types.optString;
pub const reqString = lsp_types.reqString;
pub const enumOf = lsp_types.enumOf;

/// A module's ID, a number or a string.
pub const ModuleId = jsonrpc.Id;

/// What an adapter offers, of what a client asks for (`Capabilities`).
pub const Capabilities = struct {
    configuration_done: bool = false,
    function_breakpoints: bool = false,
    conditional_breakpoints: bool = false,
    hit_conditional_breakpoints: bool = false,
    log_points: bool = false,
    instruction_breakpoints: bool = false,
    terminate: bool = false,
    /// `disconnect` may leave a program it launched running.
    terminate_debuggee: bool = false,
    restart: bool = false,
    set_variable: bool = false,
    set_expression: bool = false,
    goto_targets: bool = false,
    restart_frame: bool = false,
    step_in_targets: bool = false,
    stepping_granularity: bool = false,
    single_thread: bool = false,
    disassemble: bool = false,
    read_memory: bool = false,
    write_memory: bool = false,
    modules: bool = false,
    evaluate_for_hovers: bool = false,
    variable_type: bool = false,
};

/// A source file: by its path, or by a reference the adapter gives it.
pub const Source = struct {
    name: []const u8 = "",
    path: []const u8 = "",
    /// Its text is had from the adapter by `source`; 0 for a file.
    reference: i64 = 0,
};

pub const Thread = struct { id: i64, name: []const u8 };

pub const FrameHint = enum { normal, label, subtle };

pub const StackFrame = struct {
    id: i64,
    name: []const u8,
    source: ?Source = null,
    /// 0 where it has no line.
    line: u64 = 0,
    column: u64 = 0,
    /// Its instruction's address, as the adapter writes it (`0x...`).
    instruction_pointer: ?[]const u8 = null,
    module: ?ModuleId = null,
    hint: FrameHint = .normal,
};

pub const Scope = struct {
    name: []const u8,
    /// `arguments`, `locals`, `registers`, `returnValue` or another.
    hint: []const u8 = "",
    variables: i64,
    expensive: bool = false,
};

pub const Variable = struct {
    name: []const u8,
    value: []const u8,
    type: ?[]const u8 = null,
    /// An expression `evaluate` takes for it.
    evaluate_name: ?[]const u8 = null,
    /// Its children's reference; 0 where it has none.
    variables: i64 = 0,
    memory: ?[]const u8 = null,
    named: ?u64 = null,
    indexed: ?u64 = null,
};

pub const Breakpoint = struct {
    id: ?i64 = null,
    verified: bool,
    /// Why it is not verified, or what it is.
    message: ?[]const u8 = null,
    source: ?Source = null,
    line: u64 = 0,
    instruction: ?[]const u8 = null,
    /// `pending` or `failed` where not verified.
    reason: ?[]const u8 = null,
};

pub const Module = struct {
    id: ModuleId,
    name: []const u8,
    path: ?[]const u8 = null,
    symbol_status: ?[]const u8 = null,
    symbol_file: ?[]const u8 = null,
    address_range: ?[]const u8 = null,
};

pub const Instruction = struct {
    address: []const u8,
    bytes: ?[]const u8 = null,
    instruction: []const u8,
    symbol: ?[]const u8 = null,
    location: ?Source = null,
    line: u64 = 0,
};

/// Bytes read: from `address`, with `unreadable` bytes after them that
/// could not be read.
pub const Memory = struct { address: []const u8, unreadable: u64 = 0, data: []const u8 };

/// What `evaluate` gives.
pub const Evaluated = struct {
    result: []const u8,
    type: ?[]const u8 = null,
    variables: i64 = 0,
    memory: ?[]const u8 = null,
};

/// What `setVariable` and `setExpression` give.
pub const ValueSet = struct {
    value: []const u8,
    type: ?[]const u8 = null,
    variables: i64 = 0,
};

/// A place a thread can go to (`goto`).
pub const GotoTarget = struct {
    id: i64,
    label: []const u8,
    line: u64,
    instruction_pointer: ?[]const u8 = null,
};

/// A call a step can go into (`stepIn`'s `targetId`).
pub const StepInTarget = struct {
    id: i64,
    label: []const u8,
    /// 0 where the adapter does not say it.
    line: u64 = 0,
    column: u64 = 0,
};

fn optBool(v: ?Value, name: []const u8) bool {
    const b = get(v, name) orelse return false;
    return b == .bool and b.bool;
}

/// The integer member `name` of `v`, or null.
pub fn optInt(v: ?Value, name: []const u8) ?i64 {
    const n = get(v, name) orelse return null;
    return if (n == .integer) n.integer else null;
}

fn reqInt(v: ?Value, name: []const u8) ReadError!i64 {
    return optInt(v, name) orelse error.BadParams;
}

fn optU64(v: ?Value, name: []const u8) ?u64 {
    return std.math.cast(u64, optInt(v, name) orelse return null);
}

/// The array member `name` of `v`; empty where it is missing.
pub fn list(v: ?Value, name: []const u8) ReadError![]const Value {
    const a = get(v, name) orelse return &.{};
    return lsp_types.array(a);
}

/// The capabilities `v` gives; none where it is null.
pub fn capabilities(v: ?Value) Capabilities {
    return .{
        .configuration_done = optBool(v, "supportsConfigurationDoneRequest"),
        .function_breakpoints = optBool(v, "supportsFunctionBreakpoints"),
        .conditional_breakpoints = optBool(v, "supportsConditionalBreakpoints"),
        .hit_conditional_breakpoints = optBool(v, "supportsHitConditionalBreakpoints"),
        .log_points = optBool(v, "supportsLogPoints"),
        .instruction_breakpoints = optBool(v, "supportsInstructionBreakpoints"),
        .terminate = optBool(v, "supportsTerminateRequest"),
        // the protocol's name has no "s" here
        .terminate_debuggee = optBool(v, "supportTerminateDebuggee"),
        .restart = optBool(v, "supportsRestartRequest"),
        .set_variable = optBool(v, "supportsSetVariable"),
        .set_expression = optBool(v, "supportsSetExpression"),
        .goto_targets = optBool(v, "supportsGotoTargetsRequest"),
        .restart_frame = optBool(v, "supportsRestartFrame"),
        .step_in_targets = optBool(v, "supportsStepInTargetsRequest"),
        .stepping_granularity = optBool(v, "supportsSteppingGranularity"),
        .single_thread = optBool(v, "supportsSingleThreadExecutionRequests"),
        .disassemble = optBool(v, "supportsDisassembleRequest"),
        .read_memory = optBool(v, "supportsReadMemoryRequest"),
        .write_memory = optBool(v, "supportsWriteMemoryRequest"),
        .modules = optBool(v, "supportsModulesRequest"),
        .evaluate_for_hovers = optBool(v, "supportsEvaluateForHovers"),
        .variable_type = optBool(v, "supportsVariableType"),
    };
}

/// The source `v`, where there is one.
pub fn source(v: ?Value) ?Source {
    const s = get(v, "source") orelse return null;
    if (s != .object) return null;
    return .{
        .name = optString(s, "name") orelse "",
        .path = optString(s, "path") orelse "",
        .reference = optInt(s, "sourceReference") orelse 0,
    };
}

fn moduleId(v: ?Value, name: []const u8) ?ModuleId {
    return switch (get(v, name) orelse return null) {
        .integer => |n| .{ .number = n },
        .string => |s| .{ .string = s },
        else => null,
    };
}

/// The items of the array `name` of `body`, each read by `read`, in `arena`.
fn each(comptime T: type, arena: Allocator, body: ?Value, name: []const u8, comptime read: fn (Value) ReadError!T) ReadError![]const T {
    const items = try list(body, name);
    const out = try arena.alloc(T, items.len);
    for (items, out) |v, *o| o.* = try read(v);
    return out;
}

pub fn threads(arena: Allocator, body: ?Value) ReadError![]const Thread {
    return each(Thread, arena, body, "threads", thread);
}

fn thread(v: Value) ReadError!Thread {
    return .{ .id = try reqInt(v, "id"), .name = optString(v, "name") orelse "" };
}

pub const Stack = struct { frames: []const StackFrame, total: ?u64 };

/// `stackTrace`'s body.
pub fn stackTrace(arena: Allocator, body: ?Value) ReadError!Stack {
    return .{ .frames = try each(StackFrame, arena, body, "stackFrames", stackFrame), .total = optU64(body, "totalFrames") };
}

fn stackFrame(v: Value) ReadError!StackFrame {
    return .{
        .id = try reqInt(v, "id"),
        .name = try reqString(v, "name"),
        .source = source(v),
        .line = optU64(v, "line") orelse 0,
        .column = optU64(v, "column") orelse 0,
        .instruction_pointer = optString(v, "instructionPointerReference"),
        .module = moduleId(v, "moduleId"),
        .hint = enumOf(FrameHint, v, "presentationHint", .normal),
    };
}

pub fn scopes(arena: Allocator, body: ?Value) ReadError![]const Scope {
    return each(Scope, arena, body, "scopes", scope);
}

fn scope(v: Value) ReadError!Scope {
    return .{
        .name = try reqString(v, "name"),
        .hint = optString(v, "presentationHint") orelse "",
        .variables = try reqInt(v, "variablesReference"),
        .expensive = optBool(v, "expensive"),
    };
}

pub fn variables(arena: Allocator, body: ?Value) ReadError![]const Variable {
    return each(Variable, arena, body, "variables", variable);
}

fn variable(v: Value) ReadError!Variable {
    return .{
        .name = try reqString(v, "name"),
        .value = try reqString(v, "value"),
        .type = optString(v, "type"),
        .evaluate_name = optString(v, "evaluateName"),
        .variables = optInt(v, "variablesReference") orelse 0,
        .memory = optString(v, "memoryReference"),
        .named = optU64(v, "namedVariables"),
        .indexed = optU64(v, "indexedVariables"),
    };
}

/// `setBreakpoints`', `setFunctionBreakpoints`' and
/// `setInstructionBreakpoints`' bodies, and a
/// `breakpoint` event's single one.
pub fn breakpoints(arena: Allocator, body: ?Value) ReadError![]const Breakpoint {
    return each(Breakpoint, arena, body, "breakpoints", breakpoint);
}

pub fn breakpoint(v: Value) ReadError!Breakpoint {
    return .{
        .id = optInt(v, "id"),
        .verified = optBool(v, "verified"),
        .message = optString(v, "message"),
        .source = source(v),
        .line = optU64(v, "line") orelse 0,
        .instruction = optString(v, "instructionReference"),
        .reason = optString(v, "reason"),
    };
}

pub fn module(v: Value) ReadError!Module {
    return .{
        .id = moduleId(v, "id") orelse return error.BadParams,
        .name = try reqString(v, "name"),
        .path = optString(v, "path"),
        .symbol_status = optString(v, "symbolStatus"),
        .symbol_file = optString(v, "symbolFilePath"),
        .address_range = optString(v, "addressRange"),
    };
}

pub fn modules(arena: Allocator, body: ?Value) ReadError![]const Module {
    return each(Module, arena, body, "modules", module);
}

pub fn instructions(arena: Allocator, body: ?Value) ReadError![]const Instruction {
    return each(Instruction, arena, body, "instructions", instruction);
}

fn instruction(v: Value) ReadError!Instruction {
    return .{
        .address = try reqString(v, "address"),
        .bytes = optString(v, "instructionBytes"),
        .instruction = try reqString(v, "instruction"),
        .symbol = optString(v, "symbol"),
        .location = if (get(v, "location")) |l| if (l == .object) .{
            .name = optString(l, "name") orelse "",
            .path = optString(l, "path") orelse "",
            .reference = optInt(l, "sourceReference") orelse 0,
        } else null else null,
        .line = optU64(v, "line") orelse 0,
    };
}

/// `readMemory`'s body, its base64 data decoded in `arena`; nothing where
/// it has none.
pub fn memory(arena: Allocator, body: ?Value) ReadError!Memory {
    const text = optString(body, "data") orelse "";
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(text) catch return error.BadParams;
    const data = try arena.alloc(u8, n);
    dec.decode(data, text) catch return error.BadParams;
    return .{ .address = optString(body, "address") orelse "", .unreadable = optU64(body, "unreadableBytes") orelse 0, .data = data };
}

/// `evaluate`'s body.
pub fn evaluated(body: ?Value) ReadError!Evaluated {
    return .{
        .result = try reqString(body, "result"),
        .type = optString(body, "type"),
        .variables = optInt(body, "variablesReference") orelse 0,
        .memory = optString(body, "memoryReference"),
    };
}

/// `setVariable`'s and `setExpression`'s bodies.
pub fn valueSet(body: ?Value) ReadError!ValueSet {
    return .{
        .value = try reqString(body, "value"),
        .type = optString(body, "type"),
        .variables = optInt(body, "variablesReference") orelse 0,
    };
}

/// `gotoTargets`' body.
pub fn gotoTargets(arena: Allocator, body: ?Value) ReadError![]const GotoTarget {
    return each(GotoTarget, arena, body, "targets", gotoTarget);
}

fn gotoTarget(v: Value) ReadError!GotoTarget {
    return .{
        .id = try reqInt(v, "id"),
        .label = try reqString(v, "label"),
        .line = optU64(v, "line") orelse 0,
        .instruction_pointer = optString(v, "instructionPointerReference"),
    };
}

/// `stepInTargets`' body.
pub fn stepInTargets(arena: Allocator, body: ?Value) ReadError![]const StepInTarget {
    return each(StepInTarget, arena, body, "targets", stepInTarget);
}

fn stepInTarget(v: Value) ReadError!StepInTarget {
    return .{
        .id = try reqInt(v, "id"),
        .label = try reqString(v, "label"),
        .line = optU64(v, "line") orelse 0,
        .column = optU64(v, "column") orelse 0,
    };
}

/// `writeMemory`'s body, which an adapter may leave out.
pub fn bytesWritten(body: ?Value) ?u64 {
    return optU64(body, "bytesWritten");
}

/// The address an adapter writes (`0x...`, or decimal), or null.
pub fn address(text: []const u8) ?u64 {
    const t = std.mem.trim(u8, text, " ");
    if (std.mem.startsWith(u8, t, "0x") or std.mem.startsWith(u8, t, "0X")) return std.fmt.parseInt(u64, t[2..], 16) catch null;
    return std.fmt.parseInt(u64, t, 10) catch null;
}

test {
    _ = @import("_test/types.zig");
}
