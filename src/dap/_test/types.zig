//! Tests: the types read from answers, with what may be missing left out
//! and members not known passed over.

const std = @import("std");
const types = @import("../types.zig");

const testing = std.testing;

fn parse(arena: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
}

test "dap types: frames, scopes and variables" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const st = try types.stackTrace(a, try parse(a,
        \\{"stackFrames":[{"id":1000,"name":"main","source":{"name":"m.c","path":"C:\\p\\m.c","what":1},"line":12,"column":3,"instructionPointerReference":"0x140001010","moduleId":1,"presentationHint":"subtle","canRestart":false},
        \\{"id":1001,"name":"[external]","line":0,"column":0,"presentationHint":"deemphasized","moduleId":"k32"}],"totalFrames":2}
    ));
    try testing.expectEqual(2, st.frames.len);
    try testing.expectEqual(2, st.total);
    const f = st.frames[0];
    try testing.expectEqualStrings("main", f.name);
    try testing.expectEqualStrings("C:\\p\\m.c", (f.source orelse return error.TestMissing).path);
    try testing.expectEqual(12, f.line);
    try testing.expectEqual(0x140001010, types.address(f.instruction_pointer orelse return error.TestMissing));
    try testing.expectEqual(.subtle, f.hint);
    try testing.expectEqual(1, (f.module orelse return error.TestMissing).number);
    // a hint not known is the default
    try testing.expectEqual(.normal, st.frames[1].hint);
    try testing.expectEqualStrings("k32", (st.frames[1].module orelse return error.TestMissing).string);
    try testing.expect(st.frames[1].source == null);

    const sc = try types.scopes(a, try parse(a, "{\"scopes\":[{\"name\":\"Locals\",\"presentationHint\":\"locals\",\"variablesReference\":5,\"expensive\":false},{\"name\":\"Registers\",\"variablesReference\":6,\"expensive\":true}]}"));
    try testing.expectEqualStrings("locals", sc[0].hint);
    try testing.expect(sc[1].expensive);

    const vs = try types.variables(a, try parse(a, "{\"variables\":[{\"name\":\"x\",\"value\":\"3\",\"type\":\"int\",\"variablesReference\":0,\"memoryReference\":\"0x10\"},{\"name\":\"p\",\"value\":\"{...}\",\"variablesReference\":8,\"namedVariables\":2}]}"));
    try testing.expectEqualStrings("int", vs[0].type orelse return error.TestMissing);
    try testing.expectEqual(0, vs[0].variables);
    try testing.expectEqual(8, vs[1].variables);
    try testing.expectEqual(2, vs[1].named);
    try testing.expect(vs[1].type == null);

    // a required member missing
    try testing.expectError(error.BadParams, types.variables(a, try parse(a, "{\"variables\":[{\"name\":\"x\"}]}")));
    // no list at all is an empty one
    try testing.expectEqual(0, (try types.threads(a, null)).len);
}

test "dap types: capabilities, breakpoints, modules, instructions, memory" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const caps = types.capabilities(try parse(a, "{\"supportsConfigurationDoneRequest\":true,\"supportsReadMemoryRequest\":true,\"supportTerminateDebuggee\":true,\"supportsFunctionBreakpoints\":false,\"exceptionBreakpointFilters\":[]}"));
    try testing.expect(caps.configuration_done and caps.read_memory and caps.terminate_debuggee);
    try testing.expect(!caps.function_breakpoints and !caps.disassemble);

    const bps = try types.breakpoints(a, try parse(a, "{\"breakpoints\":[{\"id\":1,\"verified\":true,\"line\":12},{\"verified\":false,\"message\":\"no code\",\"reason\":\"failed\"}]}"));
    try testing.expectEqual(1, bps[0].id);
    try testing.expect(bps[0].verified and !bps[1].verified);
    try testing.expectEqualStrings("no code", bps[1].message orelse return error.TestMissing);

    const ms = try types.modules(a, try parse(a, "{\"modules\":[{\"id\":\"m1\",\"name\":\"a.exe\",\"path\":\"C:\\\\a.exe\",\"symbolStatus\":\"Symbols loaded.\",\"addressRange\":\"0x1-0x2\"}]}"));
    try testing.expectEqualStrings("m1", ms[0].id.string);
    try testing.expectEqualStrings("Symbols loaded.", ms[0].symbol_status orelse return error.TestMissing);
    try testing.expectError(error.BadParams, types.modules(a, try parse(a, "{\"modules\":[{\"name\":\"a\"}]}")));

    const ins = try types.instructions(a, try parse(a, "{\"instructions\":[{\"address\":\"0x10\",\"instructionBytes\":\"90\",\"instruction\":\"nop\",\"location\":{\"path\":\"m.c\"},\"line\":3}]}"));
    try testing.expectEqualStrings("nop", ins[0].instruction);
    try testing.expectEqualStrings("m.c", (ins[0].location orelse return error.TestMissing).path);

    const mem = try types.memory(a, try parse(a, "{\"address\":\"0x1000\",\"unreadableBytes\":2,\"data\":\"AQID\"}"));
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, mem.data);
    try testing.expectEqual(2, mem.unreadable);
    try testing.expectError(error.BadParams, types.memory(a, try parse(a, "{\"address\":\"0x1000\",\"data\":\"*\"}")));

    const ev = try types.evaluated(try parse(a, "{\"result\":\"42\",\"type\":\"int\",\"variablesReference\":0}"));
    try testing.expectEqualStrings("42", ev.result);
    try testing.expectEqual(16, types.address("16"));
    try testing.expectEqual(null, types.address("main"));
}
