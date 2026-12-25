//! The adapter from its client's side, on a program of the tests' own: a
//! breakpoint and the values there, steps, conditions, a library that comes
//! late, an exception, memory, instructions, pause, and the end.

const std = @import("std");
const win32 = @import("win32");
const paths = @import("rstd_dbgeng_debuggee");
const begin = @import("../adapter/begin.zig");
const harness = @import("harness.zig");
const Session = @import("Session.zig");

const testing = std.testing;
const mark = harness.mark;
const gpa = testing.allocator;

test "dbgeng adapter: arguments quoted" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for ([_][]const u8{ "plain", "two words", "a\\\"b", "end\\ ", "" }) |t| {
        try begin.quote(gpa, &out, t);
        try out.append(gpa, '|');
    }
    try testing.expectEqualStrings("plain|\"two words\"|\"a\\\\\\\"b\"|\"end\\ \"|\"\"|", out.items);
}

fn child(list: anytype, name: []const u8) !@typeInfo(@TypeOf(list)).pointer.child {
    for (list) |v| if (std.mem.eql(u8, v.name, name)) return v;
    return error.NoSuchName;
}

fn values(bits: harness.Bits) !void {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    const set = try s.launch(bits, &.{"values"}, .{}, harness.source, &.{.{ .line = mark("values_after") }});
    try testing.expect(set[0].verified);
    // its symbols were read for the breakpoint
    while (true) {
        const m = try s.until(.module);
        if (!std.mem.startsWith(u8, m.module.name, "dbgeng-debuggee")) continue;
        try testing.expectEqual(.changed, m.reason);
        try testing.expectEqualStrings("Symbols loaded", m.module.symbol_status orelse "");
        break;
    }
    const st = try s.until(.stopped);
    try testing.expectEqual(.breakpoint, st.reason);
    try testing.expectEqual(set[0].id orelse 0, st.hit_breakpoints[0]);
    const thread = st.thread orelse return error.NoThread;
    const frames = try s.frames(thread);
    try testing.expectEqualStrings("values", frames[0].name);
    try testing.expectEqualStrings("main", frames[1].name);
    try testing.expectEqual(mark("values_after"), frames[0].line);

    const scopes = (try s.ask(s.client.scopes(gpa, frames[0].id))).scopes;
    try testing.expectEqual(3, scopes.len);
    for (scopes) |x| try testing.expect(!x.expensive);
    const args = (try s.ask(s.client.variables(gpa, scopes[0].variables))).variables;
    try testing.expectEqualStrings("3", (try child(args, "seed")).value);
    const locals = (try s.ask(s.client.variables(gpa, scopes[1].variables))).variables;
    for ([_][3][]const u8{
        .{ "total", "9", "int" },
        .{ "hue", "color_green (5)", "color" },
        .{ "huge", "1234605616436508552", "unsigned long long" },
        .{ "half", "0.5", "float" },
        .{ "letter", "113 'q'", "char" },
        .{ "grid", "{{1, 2, 3}, {4, 5, 6}}", "int[2][3]" },
        .{ "nothing", "0x0", "void*" },
    }) |want| {
        const v = try child(locals, want[0]);
        try testing.expectEqualStrings(want[1], v.value);
        try testing.expectEqualStrings(want[2], v.type orelse "");
    }
    try testing.expect(std.mem.endsWith(u8, (try child(locals, "title")).value, " L\"wide\""));
    const first = try child(locals, "first");
    const members = (try s.ask(s.client.variables(gpa, first.variables))).variables;
    try testing.expectEqualStrings("{x=3, y=-4, weight=2.25}", (try child(members, "at")).value);
    try testing.expect(std.mem.endsWith(u8, (try child(members, "name")).value, " \"first\""));
    try testing.expectEqualStrings("9", (try child(members, "level")).value);
    const next = (try s.ask(s.client.variables(gpa, (try child(members, "next")).variables))).variables;
    try testing.expectEqualStrings("{x=1, y=2, weight=0.5}", (try child(next, "at")).value);

    const f = frames[0].id;
    for ([_][2][]const u8{
        .{ "first.next->at.y", "2" },
        .{ "grid[1][2]", "6" },
        .{ "*first.next", "{at={x=1, y=2, weight=0.5}, name=" },
        .{ "counter", "7" },
        .{ "total * 2 + 1", "19" },
        .{ "first.at.x == 3", "1" },
        .{ (try child(next, "at")).evaluate_name orelse "", "{x=1, y=2, weight=0.5}" },
    }) |want| {
        const got = try s.value(f, want[0]);
        try testing.expect(std.mem.startsWith(u8, got, want[1]));
    }
    try testing.expectEqualStrings("3", try s.value(frames[1].id, "argc + 1"));
    _ = try s.refused(s.client.evaluate(gpa, "no_such_thing", f, .watch));
    _ = try s.refused(s.client.evaluate(gpa, "total = 4", f, .watch));

    // values set: a local, a bit field, an enumeration, a register
    try testing.expectEqualStrings("40", (try s.ask(s.client.setExpression(gpa, "total", "40", f))).set.value);
    try testing.expectEqualStrings("40", try s.value(f, "total"));
    try testing.expectEqualStrings("30", (try s.ask(s.client.setVariable(gpa, first.variables, "level", "30"))).set.value);
    try testing.expectEqualStrings("1", try s.value(f, "first.flag"));
    try testing.expectEqualStrings("color_blue (6)", (try s.ask(s.client.setExpression(gpa, "hue", "color_blue", f))).set.value);
    _ = try s.refused(s.client.setExpression(gpa, "letter", "300", f));
    const registers = (try s.ask(s.client.variables(gpa, scopes[2].variables))).variables;
    const ip = try child(registers, if (bits == .x64) "rip" else "eip");
    try testing.expect(std.mem.startsWith(u8, ip.value, "0x"));

    const memory = (try s.ask(s.client.readMemory(gpa, (try child(locals, "huge")).memory orelse "", 0, 8))).memory;
    try testing.expectEqualSlices(u8, &.{ 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11 }, memory.data);
    _ = try s.ask(s.client.writeMemory(gpa, (try child(locals, "letter")).memory orelse "", 0, "z"));
    try testing.expectEqualStrings("122 'z'", try s.value(f, "letter"));
    const code = (try s.ask(s.client.disassemble(gpa, frames[0].instruction_pointer orelse "", -2, 6))).instructions;
    try testing.expectEqual(6, code.len);
    try testing.expectEqualStrings(frames[0].instruction_pointer orelse "", code[2].address);

    // the line again, by going back to it
    const targets = (try s.ask(s.client.gotoTargets(gpa, harness.source, mark("values_call")))).goto_targets;
    _ = try s.ask(s.client.goto(gpa, thread, targets[0].id));
    try testing.expectEqual(.goto, (try s.until(.stopped)).reason);
    try testing.expectEqual(mark("values_call"), (try s.frames(thread))[0].line);
    _ = try s.ask(s.client.continueRun(gpa, thread, false));
    try testing.expectEqual(.breakpoint, (try s.until(.stopped)).reason);
    try testing.expectEqualStrings("9", try s.value(null, "total"));
    _ = try s.ask(s.client.continueRun(gpa, thread, false));
    try testing.expectEqual(20, try s.until(.exited));
    try testing.expect(std.mem.startsWith(u8, s.output.items, "total 9 6 "));
}

test "dbgeng adapter: a breakpoint and the values there, 64 bits" {
    try values(.x64);
}

test "dbgeng adapter: a breakpoint and the values there, 32 bits" {
    try values(.x86);
}

test "dbgeng adapter: steps, and breakpoints with conditions" {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    _ = try s.launch(.x64, &.{"loop"}, .{ .stopOnEntry = true }, harness.source, &.{.{ .line = mark("loop_body"), .condition = "i == 3" }});
    const st = try s.until(.stopped);
    try testing.expectEqual(.entry, st.reason);
    const thread = st.thread orelse return error.NoThread;
    try testing.expectEqual(mark("main_first"), (try s.frames(thread))[0].line);
    _ = try s.ask(s.client.continueRun(gpa, thread, false));
    try testing.expectEqual(.breakpoint, (try s.until(.stopped)).reason);
    try testing.expectEqualStrings("3", try s.value(null, "i"));
    // out of the function, over breakpoints whose condition does not hold
    _ = try s.ask(s.client.stepOut(gpa, thread, .line));
    try testing.expectEqual(.step, (try s.until(.stopped)).reason);
    try testing.expectEqualStrings("main", (try s.frames(thread))[0].name);
    _ = try s.ask(s.client.continueRun(gpa, thread, false));
    try testing.expectEqual(15, try s.until(.exited));
}

test "dbgeng adapter: a step over a false condition, hits, a message, a function, into" {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    const bps = [_]@import("../../../../dap/Client.zig").SourceBreakpoint{ .{ .line = mark("values_call") }, .{ .line = mark("add_sum"), .condition = "a == 99" }, .{ .line = mark("add_return"), .logMessage = "sum {sum} of {a}" } };
    _ = try s.launch(.x64, &.{"values"}, .{}, harness.source, &bps);
    const thread = (try s.until(.stopped)).thread orelse return error.NoThread;
    _ = try s.ask(s.client.next(gpa, thread, .line));
    try testing.expectEqual(.step, (try s.until(.stopped)).reason);
    try testing.expectEqual(mark("values_after"), (try s.frames(thread))[0].line);
    try testing.expect(std.mem.find(u8, s.output.items, "sum 9 of 3\n") != null);
    // into a function of the C runtime's library, which has no lines, is over it
    _ = try s.ask(s.client.next(gpa, thread, .line));
    _ = try s.until(.stopped);
    _ = try s.ask(s.client.next(gpa, thread, .line));
    _ = try s.until(.stopped);
    _ = try s.ask(s.client.stepIn(gpa, thread, .line));
    _ = try s.until(.stopped);
    try testing.expectEqual(mark("values_return"), (try s.frames(thread))[0].line);
}

test "dbgeng adapter: into a function, and one by name" {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    const a = s.arena.allocator();
    _ = try s.ask(s.client.launch(gpa, .{ .program = try harness.program(a, .x64), .args = [_][]const u8{"values"} }));
    try s.until(.initialized);
    const set = (try s.ask(s.client.setFunctionBreakpoints(gpa, &.{ .{ .name = "values" }, .{ .name = "nowhere_at_all" } }))).breakpoints;
    try testing.expect(set[0].verified and !set[1].verified);
    _ = try s.ask(s.client.configurationDone(gpa));
    const thread = (try s.until(.stopped)).thread orelse return error.NoThread;
    try testing.expectEqualStrings("3", try s.value(null, "seed"));
    _ = try s.ask(s.client.setBreakpoints(gpa, harness.source, &.{.{ .line = mark("values_call") }}));
    _ = try s.ask(s.client.continueRun(gpa, thread, false));
    _ = try s.until(.stopped);
    _ = try s.ask(s.client.stepIn(gpa, thread, .line));
    try testing.expectEqual(.step, (try s.until(.stopped)).reason);
    try testing.expectEqualStrings("add", (try s.frames(thread))[0].name);
}

test "dbgeng adapter: a breakpoint in a library that comes late" {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    const a = s.arena.allocator();
    const plugin = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, paths.plugin, a);
    const set = try s.launch(.x64, &.{ "load", plugin }, .{}, paths.plugin_source, &.{.{ .line = 3 }});
    try testing.expect(!set[0].verified);
    const st = try s.until(.stopped);
    try testing.expectEqual(.breakpoint, st.reason);
    try testing.expectEqualStrings("plugin_work", (try s.frames(st.thread orelse return error.NoThread))[0].name);
    try testing.expectEqualStrings("4", try s.value(null, "by"));
    _ = try s.ask(s.client.continueRun(gpa, st.thread orelse 0, false));
    try testing.expectEqual(13, try s.until(.exited));
}

test "dbgeng adapter: an exception, and what the program writes" {
    {
        var s: Session = undefined;
        try s.start(.{});
        defer s.end(false);
        _ = try s.launch(.x64, &.{"crash"}, .{}, harness.source, &.{});
        const st = try s.until(.stopped);
        try testing.expectEqual(.exception, st.reason);
        try testing.expect(std.mem.find(u8, st.text orelse "", "c0000005") != null);
        try testing.expectEqual(mark("crash_write"), (try s.frames(st.thread orelse return error.NoThread))[0].line);
        _ = try s.ask(s.client.terminate(gpa));
        _ = try s.until(.exited);
    }
    {
        var s: Session = undefined;
        try s.start(.{});
        defer s.end(false);
        _ = try s.launch(.x64, &.{ "say", "two words" }, .{}, harness.source, &.{});
        try testing.expectEqual(5, try s.until(.exited));
        for ([_][]const u8{ "said once", "an error line", "two words in a variable" }) |t| try testing.expect(std.mem.find(u8, s.output.items, t) != null);
    }
}

test "dbgeng adapter: a pause, and a breakpoint set as it runs, 64 bits" {
    try paused(.x64);
}

test "dbgeng adapter: a pause, and a breakpoint set as it runs, 32 bits" {
    try paused(.x86);
}

fn paused(bits: harness.Bits) !void {
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    _ = try s.launch(bits, &.{"wait"}, .{}, harness.source, &.{});
    const running = (try s.ask(s.client.threads(gpa))).threads;
    // into its loop, asleep
    win32.kernel32.Sleep(300);
    _ = try s.ask(s.client.pause(gpa, running[0].id));
    const st = try s.until(.stopped);
    try testing.expectEqual(.pause, st.reason);
    try testing.expectEqual(running[0].id, st.thread orelse 0);
    try testing.expect((try s.ask(s.client.threads(gpa))).threads.len >= 2);
    // asleep in Windows, with the program's own frames under it
    for (try s.frames(running[0].id)) |f| {
        if (!std.mem.eql(u8, f.name, "main")) continue;
        try testing.expect(std.mem.endsWith(u8, try s.value(f.id, "what"), " \"wait\""));
        break;
    } else return error.NoMain;
    // a step leaves the call it waits in, back in the program's bits
    _ = try s.ask(s.client.next(gpa, running[0].id, .line));
    try testing.expectEqual(.step, (try s.until(.stopped)).reason);
    try testing.expect((try s.frames(running[0].id)).len > 1);
    // a breakpoint set as it runs
    _ = try s.ask(s.client.continueRun(gpa, running[0].id, false));
    const set = (try s.ask(s.client.setBreakpoints(gpa, harness.source, &.{.{ .line = mark("wait_round"), .hitCondition = "3" }}))).breakpoints;
    try testing.expect(set[0].verified);
    try testing.expectEqual(.breakpoint, (try s.until(.stopped)).reason);
    for (try s.frames(running[0].id)) |f| if (std.mem.eql(u8, f.name, "main")) {
        _ = try s.ask(s.client.setExpression(gpa, "go_on", "1", f.id));
    };
    _ = try s.ask(s.client.continueRun(gpa, running[0].id, false));
    // the third round was the one it stopped at, and it does at each after
    try testing.expectEqual(21, try s.until(.exited));
}
