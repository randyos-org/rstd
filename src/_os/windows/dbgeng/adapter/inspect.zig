//! The requests that look at the stopped program: its threads, stacks,
//! values, memory, instructions, modules and sources.

const std = @import("std");
const Server = @import("../../../../dap/Server.zig");
const types = @import("../../../../dap/types.zig");
const Adapter = @import("Adapter.zig");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const running = @import("running.zig");

const Allocator = std.mem.Allocator;
const Error = Adapter.Error;
const Request = Server.Request;

pub fn threads(s: *Adapter, _: Allocator, r: Request) Error!void {
    try s.respond(r, .{ .threads = s.thread_list });
}

// a frame's ID is its thread, the engine's, and its place in the stack, and
// is never 0
const index_bits = 10;
comptime {
    std.debug.assert(Engine.max_frames < 1 << index_bits);
}

fn frameId(at: Language.At) u64 {
    return (@as(u64, at.thread + 1) << index_bits) | at.index;
}

fn frameOf(id: u64) ?Language.At {
    const thread = std.math.cast(u32, id >> index_bits) orelse return null;
    if (thread == 0) return null;
    return .{ .thread = thread - 1, .index = @intCast(id & ((1 << index_bits) - 1)) };
}

/// The frame `r` names, else the one stopped; null where it is none.
fn frameIn(s: *Adapter, r: Request) ?Language.At {
    const e = s.engine orelse return null;
    if (Adapter.intArgument(u64, r, "frameId")) |id| if (id != 0) return frameOf(id);
    return .{ .thread = e.state.thread, .index = 0 };
}

const Source = struct { name: []const u8, path: []const u8 };

fn sourceOf(file: []const u8) Source {
    return .{ .name = std.Io.Dir.path.basename(file), .path = file };
}

pub fn stackTrace(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const id = Adapter.intArgument(u32, r, "threadId") orelse 0;
    const thread = e.threadOf(id) orelse return s.fail(r, "There is no such thread.");
    const frames = try e.stack(thread);
    const from = @min(Adapter.intArgument(usize, r, "startFrame") orelse 0, frames.len);
    const levels = Adapter.intArgument(usize, r, "levels") orelse 0;
    const shown = frames[from..][0..if (levels == 0) frames.len - from else @min(levels, frames.len - from)];
    const Told = struct {
        id: u64,
        name: []const u8,
        source: ?Source,
        line: u32,
        column: u32,
        instructionPointerReference: []const u8,
        moduleId: ?[]const u8,
        presentationHint: ?[]const u8,
    };
    const out = try a.alloc(Told, shown.len);
    for (shown, out, from..) |f, *o, i| {
        const name = if (f.name.len == 0) try a.print("0x{x}", .{f.instruction}) else try s.options.language.functionName(a, f.name);
        o.* = .{
            .id = frameId(.{ .thread = thread, .index = @intCast(i) }),
            // one that is not the program's own says whose it is
            .name = if (f.file == null and f.module.len != 0) try a.print("{s}!{s}", .{ f.module, name }) else name,
            .source = if (f.file) |file| sourceOf(file) else null,
            .line = f.line,
            .column = if (f.file == null) 0 else 1,
            .instructionPointerReference = try a.print("0x{x}", .{f.instruction}),
            .moduleId = if (e.moduleBase(f.place)) |b| try a.print("0x{x}", .{b}) else null,
            .presentationHint = if (f.file == null) "subtle" else null,
        };
    }
    try s.respond(r, .{ .stackFrames = out, .totalFrames = frames.len });
}

/// A frame's registers are the adapter's own: a reference of theirs is this
/// and the frame's ID.
const registers_reference = Language.max_reference;

pub fn scopes(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const at = frameIn(s, r) orelse return s.fail(r, "There is no such frame.");
    if (!try e.select(at.thread, at.index)) return s.fail(r, "There is no such frame.");
    const Told = struct { name: []const u8, presentationHint: []const u8, variablesReference: u64, expensive: bool };
    var out: std.ArrayList(Told) = .empty;
    for (try s.options.language.scopes(e, a, at)) |x| try out.append(a, .{ .name = x.name, .presentationHint = @tagName(x.kind), .variablesReference = x.reference, .expensive = false });
    try out.append(a, .{ .name = "Registers", .presentationHint = "registers", .variablesReference = registers_reference + frameId(at), .expensive = false });
    try s.respond(r, .{ .scopes = out.items });
}

const Variable = struct {
    name: []const u8,
    value: []const u8,
    type: ?[]const u8 = null,
    evaluateName: ?[]const u8 = null,
    variablesReference: u32 = 0,
    namedVariables: ?u32 = null,
    indexedVariables: ?u32 = null,
    memoryReference: ?[]const u8 = null,
};

fn some(text: []const u8) ?[]const u8 {
    return if (text.len == 0) null else text;
}

fn addressText(a: Allocator, address: ?u64) Allocator.Error!?[]const u8 {
    return try a.print("0x{x}", .{address orelse return null});
}

pub fn variables(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const reference = Adapter.intArgument(u64, r, "variablesReference") orelse 0;
    if (reference >= registers_reference) return registers(s, a, r, reference - registers_reference);
    const range: Language.Range = .{ .start = Adapter.intArgument(u32, r, "start") orelse 0, .count = Adapter.intArgument(u32, r, "count") orelse 0 };
    const list = try s.options.language.children(e, a, @intCast(reference), range);
    const out = try a.alloc(Variable, list.len);
    for (list, out) |v, *o| o.* = .{
        .name = v.name,
        .value = v.text,
        .type = some(v.type),
        .evaluateName = some(v.path),
        .variablesReference = v.reference,
        .namedVariables = if (v.named == 0) null else v.named,
        .indexedVariables = if (v.indexed == 0) null else v.indexed,
        .memoryReference = try addressText(a, v.address),
    };
    try s.respond(r, .{ .variables = out });
}

fn registers(s: *Adapter, a: Allocator, r: Request, id: u64) Error!void {
    const e = s.engine orelse return;
    const at = frameOf(id) orelse return s.fail(r, "There is no such frame.");
    if (!try e.select(at.thread, at.index)) return s.fail(r, "There is no such frame.");
    const list = try e.allRegisters(a);
    const out = try a.alloc(Variable, list.len);
    for (list, out) |x, *o| o.* = .{ .name = x.name, .value = try registerText(a, x), .evaluateName = try a.print("@{s}", .{x.name}) };
    try s.respond(r, .{ .variables = out });
}

fn registerText(a: Allocator, x: Engine.Register) Allocator.Error![]const u8 {
    const digits: usize = @as(usize, x.size) * 2;
    if (x.kind == .float and x.size == 10) return a.print("{d}", .{@as(f64, @floatCast(@as(f80, @bitCast(std.mem.readInt(u80, x.bytes[0..10], .little)))))});
    const full = try a.print("{x:0>32}", .{std.mem.readInt(u128, &x.bytes, .little)});
    return a.print("0x{s}", .{full[full.len - digits ..]});
}

pub fn evaluate(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const text = types.optString(r.arguments, "expression") orelse return s.fail(r, "The expression is missing.");
    const context = types.optString(r.arguments, "context") orelse "repl";
    const use: Language.Use = if (std.mem.eql(u8, context, "hover")) .hover else if (std.mem.eql(u8, context, "repl")) .typed else .watch;
    switch (try s.options.language.evaluate(e, a, frameIn(s, r), text, use)) {
        .failed => |why| try s.fail(r, why),
        .is => |v| {
            try s.respond(r, .{
                .result = v.text,
                .type = some(v.type),
                .variablesReference = v.reference,
                .namedVariables = if (v.named == 0) null else v.named,
                .indexedVariables = if (v.indexed == 0) null else v.indexed,
                .memoryReference = try addressText(a, v.address),
            });
            // an expression typed in may have changed anything
            if (use == .typed) try s.event("invalidated", .{ .areas = &[_][]const u8{"variables"} });
        },
    }
}

fn respondSet(s: *Adapter, r: Request, done: Language.Answer(Language.Value)) Error!void {
    switch (done) {
        .failed => |why| try s.fail(r, why),
        .is => |v| try s.respond(r, .{ .value = v.text, .type = some(v.type), .variablesReference = v.reference }),
    }
}

pub fn setVariable(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const reference = Adapter.intArgument(u64, r, "variablesReference") orelse 0;
    const name = types.optString(r.arguments, "name") orelse "";
    const value = types.optString(r.arguments, "value") orelse "";
    if (reference >= registers_reference) {
        const at = frameOf(reference - registers_reference) orelse return s.fail(r, "There is no such frame.");
        return respondSet(s, r, try s.options.language.assign(e, a, at, try a.print("@{s}", .{name}), value));
    }
    try respondSet(s, r, try s.options.language.setChild(e, a, @intCast(reference), name, value));
}

pub fn setExpression(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const path = types.optString(r.arguments, "expression") orelse "";
    const value = types.optString(r.arguments, "value") orelse "";
    try respondSet(s, r, try s.options.language.assign(e, a, frameIn(s, r), path, value));
}

/// The address `memoryReference` and `offset` give; null where it is none.
fn addressIn(r: Request) ?u64 {
    const base = types.address(types.optString(r.arguments, "memoryReference") orelse return null) orelse return null;
    return base +% @as(u64, @bitCast(types.optInt(r.arguments, "offset") orelse 0));
}

/// The most of memory, and of instructions, given at once.
const max_memory = 1 << 24;
const max_instructions = 1 << 14;

pub fn readMemory(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const address = addressIn(r) orelse return s.fail(r, "There is no such address.");
    const count = @min(Adapter.intArgument(usize, r, "count") orelse 0, max_memory);
    const buf = try a.alloc(u8, count);
    const got = e.read(address, buf);
    const encoder = std.base64.standard.Encoder;
    const text = try a.alloc(u8, encoder.calcSize(got));
    try s.respond(r, .{ .address = try a.print("0x{x}", .{address}), .unreadableBytes = count - got, .data = encoder.encode(text, buf[0..got]) });
}

pub fn writeMemory(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const address = addressIn(r) orelse return s.fail(r, "There is no such address.");
    const m = types.memory(a, r.arguments) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return s.fail(r, "The bytes are not in base64."),
    };
    const put = e.write(address, m.data);
    const partly = types.get(r.arguments, "allowPartial");
    const may_be_part = if (partly) |v| v == .bool and v.bool else false;
    if (put < m.data.len and !may_be_part) return s.fail(r, "The memory cannot be written.");
    e.forgetStop();
    try s.respond(r, .{ .bytesWritten = put });
}

pub fn disassemble(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const Told = struct {
        address: []const u8,
        instructionBytes: ?[]const u8 = null,
        instruction: []const u8,
        symbol: ?[]const u8 = null,
        location: ?Source = null,
        line: ?u32 = null,
        presentationHint: ?[]const u8 = null,
    };
    var at = addressIn(r) orelse return s.fail(r, "There is no such address.");
    const count = @min(Adapter.intArgument(usize, r, "instructionCount") orelse 0, max_instructions);
    const delta = std.math.lossyCast(i32, types.optInt(r.arguments, "instructionOffset") orelse 0);
    if (delta != 0) at = e.nearInstruction(at, delta) orelse at;
    const out = try a.alloc(Told, count);
    var last: ?struct { file: []const u8, line: u32 } = null;
    for (out) |*o| {
        const address = try a.print("0x{x}", .{at});
        const i = try e.disassemble(a, at) orelse {
            o.* = .{ .address = address, .instruction = "??", .presentationHint = "invalid" };
            at +%= 1;
            continue;
        };
        o.* = .{ .address = address, .instructionBytes = i.bytes, .instruction = i.text };
        if (try e.symbolAt(a, at)) |x| if (x.displacement == 0) {
            o.symbol = x.name;
        };
        // the source where it changes
        if (try e.sourceAt(a, at)) |x| {
            const same = if (last) |l| l.line == x.line and std.mem.eql(u8, l.file, x.file) else false;
            if (!same) {
                o.location = sourceOf(x.file);
                o.line = x.line;
                last = .{ .file = x.file, .line = x.line };
            }
        }
        at = i.next;
    }
    try s.respond(r, .{ .instructions = out });
}

pub fn modules(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const list = try e.modules(a);
    const from = @min(Adapter.intArgument(usize, r, "startModule") orelse 0, list.len);
    const count = Adapter.intArgument(usize, r, "moduleCount") orelse 0;
    const shown = list[from..][0..if (count == 0) list.len - from else @min(count, list.len - from)];
    const out = try a.alloc(running.Told, shown.len);
    for (shown, out) |m, *o| o.* = try running.moduleOf(a, m);
    try s.respond(r, .{ .modules = out, .totalModules = list.len });
}

pub fn loadedSources(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    var out: std.ArrayList(Source) = .empty;
    for (try e.modules(a)) |m| {
        if (m.symbols != .loaded) continue;
        for (try e.sources(a, m.base)) |file| try out.append(a, sourceOf(file));
    }
    try s.respond(r, .{ .sources = out.items });
}
