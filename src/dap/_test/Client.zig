//! Tests: each request's body, and what the adapter's answers, events and
//! requests mean to the client.

const std = @import("std");
const Client = @import("../Client.zig");
const messages = @import("../messages.zig");
const types = @import("../types.zig");
const member = @import("member.zig").member;

const Allocator = std.mem.Allocator;
const testing = std.testing;

fn parse(arena: Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
}

/// The command and arguments of the request `body`, checked to be `seq`.
fn checkRequest(arena: Allocator, body: []const u8, seq: i64, command: []const u8) !?std.json.Value {
    const r = (try messages.parse(arena, body)).request;
    try testing.expectEqual(seq, r.seq);
    try testing.expectEqualStrings(command, r.command);
    return r.arguments;
}

/// The adapter's answer to request `seq`.
fn ok(arena: Allocator, seq: i64, command: []const u8, body: anytype) ![]u8 {
    return messages.response(arena, 100 + seq, seq, command, body);
}

test "dap client: each request written, each answer read" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    const init = try checkRequest(a, try c.initialize(a, .{ .client_id = "riptide", .client_name = "RIPTIDE", .adapter_id = "fake" }), 1, "initialize");
    try testing.expect((try member(init, &.{"linesStartAt1"})).bool);
    try testing.expectEqualStrings("path", (try member(init, &.{"pathFormat"})).string);
    try testing.expect(!(try member(init, &.{"supportsRunInTerminalRequest"})).bool);
    try testing.expect(c.waits(.initialize));
    const caps = try c.handle(a, try ok(a, 1, "initialize", .{ .supportsConfigurationDoneRequest = true, .supportsDisassembleRequest = true }));
    try testing.expectEqual(.initialize, caps.answered.asked);
    try testing.expect(caps.answered.result.capabilities.configuration_done);
    try testing.expect(caps.answered.result.capabilities.disassemble and !caps.answered.result.capabilities.read_memory);
    try testing.expect(!c.waits(.initialize));
    // an answer to nothing asked
    try testing.expect(try c.handle(a, try ok(a, 1, "initialize", null)) == .none);

    const la = try checkRequest(a, try c.launch(a, .{ .program = "C:\\p\\a.exe", .stopOnEntry = false }), 2, "launch");
    try testing.expectEqualStrings("C:\\p\\a.exe", (try member(la, &.{"program"})).string);
    try testing.expect((try c.handle(a, try ok(a, 2, "launch", null))).answered.result == .done);
    _ = try checkRequest(a, try c.attach(a, .{ .pid = 4 }), 3, "attach");

    const sb = try checkRequest(a, try c.setBreakpoints(a, "C:\\p\\m.c", &.{ .{ .line = 3 }, .{ .line = 9, .condition = "i > 2", .logMessage = "i is {i}" } }), 4, "setBreakpoints");
    try testing.expectEqualStrings("C:\\p\\m.c", (try member(sb, &.{ "source", "path" })).string);
    const list = (try member(sb, &.{"breakpoints"})).array.items;
    try testing.expectEqual(9, (try member(list[1], &.{"line"})).integer);
    try testing.expectEqualStrings("i > 2", (try member(list[1], &.{"condition"})).string);
    try testing.expectEqualStrings("i is {i}", (try member(list[1], &.{"logMessage"})).string);
    try testing.expect(list[0].object.get("condition") == null);
    try testing.expect(list[0].object.get("logMessage") == null);
    const bps = try c.handle(a, try ok(a, 4, "setBreakpoints", .{ .breakpoints = &[_]struct { id: i64, verified: bool }{ .{ .id = 1, .verified = true }, .{ .id = 2, .verified = false } } }));
    try testing.expectEqual(2, bps.answered.result.breakpoints.len);
    const fb = try checkRequest(a, try c.setFunctionBreakpoints(a, &.{.{ .name = "main" }}), 5, "setFunctionBreakpoints");
    try testing.expectEqualStrings("main", (try member((try member(fb, &.{"breakpoints"})).array.items[0], &.{"name"})).string);
    try testing.expect(try checkRequest(a, try c.configurationDone(a), 6, "configurationDone") == null);

    const co = try checkRequest(a, try c.continueRun(a, 1, false), 7, "continue");
    try testing.expectEqual(1, (try member(co, &.{"threadId"})).integer);
    try testing.expect(!(try c.handle(a, try ok(a, 7, "continue", .{ .allThreadsContinued = false }))).answered.result.continued);
    const nx = try checkRequest(a, try c.next(a, 1, .instruction), 8, "next");
    try testing.expectEqualStrings("instruction", (try member(nx, &.{"granularity"})).string);
    _ = try checkRequest(a, try c.stepIn(a, 1, .line), 9, "stepIn");
    _ = try checkRequest(a, try c.stepOut(a, 1, .statement), 10, "stepOut");
    _ = try checkRequest(a, try c.pause(a, 1), 11, "pause");

    _ = try checkRequest(a, try c.threads(a), 12, "threads");
    const th = try c.handle(a, try ok(a, 12, "threads", .{ .threads = &[_]struct { id: i64, name: []const u8 }{.{ .id = 1, .name = "main" }} }));
    try testing.expectEqualStrings("main", th.answered.result.threads[0].name);
    const stk = try checkRequest(a, try c.stackTrace(a, 1, 0, 20), 13, "stackTrace");
    try testing.expectEqual(20, (try member(stk, &.{"levels"})).integer);
    const frames = try c.handle(a, try ok(a, 13, "stackTrace", .{ .stackFrames = &[_]struct { id: i64, name: []const u8, line: u64, column: u64 }{.{ .id = 1000, .name = "main", .line = 4, .column = 1 }} }));
    try testing.expectEqual(1000, frames.answered.result.stack.frames[0].id);
    _ = try checkRequest(a, try c.scopes(a, 1000), 14, "scopes");
    const vr = try checkRequest(a, try c.variables(a, 5), 15, "variables");
    try testing.expectEqual(5, (try member(vr, &.{"variablesReference"})).integer);
    const ev = try checkRequest(a, try c.evaluate(a, "x + 1", null, .watch), 16, "evaluate");
    try testing.expectEqualStrings("watch", (try member(ev, &.{"context"})).string);
    try testing.expect((ev orelse return error.TestMissing).object.get("frameId") == null);
    const evd = try c.handle(a, try ok(a, 16, "evaluate", .{ .result = "4", .variablesReference = 0 }));
    try testing.expectEqualStrings("4", evd.answered.result.evaluated.result);
    const dis = try checkRequest(a, try c.disassemble(a, "0x1000", -4, 16), 17, "disassemble");
    try testing.expectEqual(-4, (try member(dis, &.{"instructionOffset"})).integer);
    const rm = try checkRequest(a, try c.readMemory(a, "0x1000", 8, 64), 18, "readMemory");
    try testing.expectEqual(64, (try member(rm, &.{"count"})).integer);
    const mem = try c.handle(a, try ok(a, 18, "readMemory", .{ .address = "0x1008", .data = "AAE=" }));
    try testing.expectEqualSlices(u8, &.{ 0, 1 }, mem.answered.result.memory.data);
    _ = try checkRequest(a, try c.terminate(a), 19, "terminate");
    const dc = try checkRequest(a, try c.disconnect(a, true), 20, "disconnect");
    try testing.expect((try member(dc, &.{"terminateDebuggee"})).bool);
    try testing.expectEqual(21, c.nextSeq());
}

test "dap client: values, memory and the next statement set" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    const ib = try checkRequest(a, try c.setInstructionBreakpoints(a, &.{.{ .instructionReference = "0x1000", .condition = "x", .hitCondition = "3" }}), 1, "setInstructionBreakpoints");
    try testing.expectEqualStrings("0x1000", (try member((try member(ib, &.{"breakpoints"})).array.items[0], &.{"instructionReference"})).string);
    const got = try c.handle(a, try ok(a, 1, "setInstructionBreakpoints", .{ .breakpoints = &[_]struct { id: i64, verified: bool }{.{ .id = 7, .verified = true }} }));
    try testing.expectEqual(7, got.answered.result.breakpoints[0].id);

    const sv = try checkRequest(a, try c.setVariable(a, 10, "x", "5"), 2, "setVariable");
    try testing.expectEqual(10, (try member(sv, &.{"variablesReference"})).integer);
    try testing.expectEqualStrings("x", (try member(sv, &.{"name"})).string);
    const set = try c.handle(a, try ok(a, 2, "setVariable", .{ .value = "5", .type = "int" }));
    try testing.expectEqualStrings("5", set.answered.result.set.value);
    const se = try checkRequest(a, try c.setExpression(a, "p->x", "6", 1000), 3, "setExpression");
    try testing.expectEqualStrings("p->x", (try member(se, &.{"expression"})).string);
    try testing.expectEqual(1000, (try member(se, &.{"frameId"})).integer);
    // an answer without the value it now has cannot be read
    try testing.expect(try c.handle(a, try ok(a, 3, "setExpression", null)) == .failed);

    const gt = try checkRequest(a, try c.gotoTargets(a, "C:\\p\\m.c", 14), 4, "gotoTargets");
    try testing.expectEqualStrings("C:\\p\\m.c", (try member(gt, &.{ "source", "path" })).string);
    const targets = try c.handle(a, try ok(a, 4, "gotoTargets", .{ .targets = &[_]struct { id: i64, label: []const u8, line: u64 }{.{ .id = 3, .label = "main", .line = 14 }} }));
    try testing.expectEqual(3, targets.answered.result.goto_targets[0].id);
    const go = try checkRequest(a, try c.goto(a, 1, 3), 5, "goto");
    try testing.expectEqual(3, (try member(go, &.{"targetId"})).integer);
    try testing.expect((try c.handle(a, try ok(a, 5, "goto", null))).answered.result == .done);

    const wm = try checkRequest(a, try c.writeMemory(a, "0x1000", 2, &.{ 0, 1 }), 6, "writeMemory");
    try testing.expectEqualStrings("AAE=", (try member(wm, &.{"data"})).string);
    try testing.expectEqual(2, (try member(wm, &.{"offset"})).integer);
    try testing.expectEqual(2, (try c.handle(a, try ok(a, 6, "writeMemory", .{ .bytesWritten = 2 }))).answered.result.written);
    _ = try c.writeMemory(a, "0x1000", 0, &.{1});
    try testing.expectEqual(null, (try c.handle(a, try ok(a, 7, "writeMemory", null))).answered.result.written);

    const st = try checkRequest(a, try c.stepInTargets(a, 1000), 8, "stepInTargets");
    try testing.expectEqual(1000, (try member(st, &.{"frameId"})).integer);
    const calls = try c.handle(a, try ok(a, 8, "stepInTargets", .{ .targets = &[_]struct { id: i64, label: []const u8, column: u64 }{ .{ .id = 5, .label = "g", .column = 9 }, .{ .id = 6, .label = "f", .column = 7 } } }));
    try testing.expectEqualStrings("f", calls.answered.result.step_in_targets[1].label);
    try testing.expectEqual(9, calls.answered.result.step_in_targets[0].column);
    const si = try checkRequest(a, try c.stepInTarget(a, 1, 6), 9, "stepIn");
    try testing.expectEqual(6, (try member(si, &.{"targetId"})).integer);
    const rf = try checkRequest(a, try c.restartFrame(a, 1001), 10, "restartFrame");
    try testing.expectEqual(1001, (try member(rf, &.{"frameId"})).integer);
    try testing.expect((try c.handle(a, try ok(a, 10, "restartFrame", null))).answered.result == .done);
    const caps = types.capabilities(try parse(a, "{\"supportsRestartFrame\":true,\"supportsStepInTargetsRequest\":true}"));
    try testing.expect(caps.restart_frame and caps.step_in_targets);
}

test "dap client: failures, events, and the adapter's requests" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    _ = try c.launch(a, .{ .program = "x" });
    const failed = try c.handle(a, try messages.errorResponse(a, 50, 1, "launch", "There is no program x."));
    try testing.expectEqual(.launch, failed.failed.asked);
    try testing.expectEqualStrings("There is no program x.", failed.failed.message);
    // a body that does not say what the request asks for
    _ = try c.scopes(a, 1);
    const unread = try c.handle(a, try messages.response(a, 51, 2, "scopes", .{ .scopes = &[_]struct { variablesReference: i64 }{.{ .variablesReference = 1 }} }));
    try testing.expectEqual(.scopes, unread.failed.asked);

    const stop = try c.handle(a, try messages.event(a, 52, "stopped", .{ .reason = "breakpoint", .threadId = 1, .futureField = .{ .x = 1 } }));
    try testing.expectEqual(1, stop.event.stopped.thread);
    // an event not known, and one that cannot be read, are passed over
    try testing.expect(try c.handle(a, try messages.event(a, 53, "invalidated", .{ .areas = &[_][]const u8{"all"} })) == .none);
    try testing.expect(try c.handle(a, try messages.event(a, 54, "exited", .{ .code = 1 })) == .none);
    try testing.expect(try c.handle(a, "not json") == .none);

    // the adapter's request is refused, with the client's next seq
    const reply = try c.handle(a, try messages.request(a, 55, "runInTerminal", .{ .args = &[_][]const u8{"x"} }));
    const r = (try messages.parse(a, reply.reply)).response;
    try testing.expect(!r.success);
    try testing.expectEqual(55, r.request_seq);
    try testing.expectEqual(3, r.seq);
    try testing.expectEqualStrings("runInTerminal", r.command);
    try testing.expectEqual(4, c.nextSeq());
}
