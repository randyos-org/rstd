//! The engine on a program of its own, of 64 and of 32 bits: a run to a
//! line, steps, the values there, an exception, output and the exit.

const std = @import("std");
const Engine = @import("../Engine.zig");
const code = @import("../code.zig");
const harness = @import("harness.zig");

const testing = std.testing;
const mark = harness.mark;

test "dbgeng: an instruction's line" {
    const i = code.parse("00000001`40001000 4883ec28        sub     rsp,28h\n");
    try testing.expectEqualStrings("4883ec28", i.bytes);
    try testing.expectEqualStrings("sub     rsp,28h", i.text);
}

fn valueOf(r: *harness.Run, list: []const Engine.Variable, name: []const u8) !u64 {
    for (list) |v| if (std.mem.eql(u8, v.name, name)) {
        var bytes: [8]u8 = @splat(0);
        switch (v.place) {
            .memory => |at| _ = r.e.read(at, bytes[0..@min(v.size, 8)]),
            .register => |reg| bytes = reg.bytes[0..8].*,
            .constant => |c| return c,
            .nowhere => return error.Nowhere,
        }
        return std.mem.readInt(u64, &bytes, .little);
    };
    return error.NoSuchVariable;
}

fn runTo(bits: harness.Bits) !void {
    var r: harness.Run = try .start(bits, "values");
    defer r.deinit();
    const a = r.arena.allocator();
    try testing.expectEqual(if (bits == .x64) Engine.Machine.x64 else .x86, r.e.machine);

    const bp = (try r.e.breakAtLine(a, harness.source, mark("add_sum"))) orelse return error.NoCode;
    try testing.expectEqual(mark("add_sum"), bp.line);
    try testing.expectEqual(null, try r.e.breakAtLine(a, "no_such_file.c", 1));
    const hit = try r.go(.go);
    try testing.expectEqual(bp.id, hit.breakpoint.id);
    const thread = hit.breakpoint.thread;
    const frames = try r.e.stack(thread);
    try testing.expect(frames.len >= 3);
    for ([_][]const u8{ "add", "values", "main" }, frames[0..3]) |name, f| try testing.expectEqualStrings(name, f.name);
    try testing.expectEqual(mark("add_sum"), frames[0].line);
    try testing.expectEqual(mark("values_call"), frames[1].line);
    try testing.expect(std.ascii.endsWithIgnoreCase(frames[0].file orelse "", "debuggee.c"));

    const args = try r.e.variables(a, thread, 0);
    try testing.expectEqual(3, try valueOf(&r, args, "a"));
    try testing.expectEqual(6, try valueOf(&r, args, "b"));
    const caller = try r.e.variables(a, thread, 1);
    try testing.expectEqual(3, try valueOf(&r, caller, "seed"));
    try testing.expectEqual(0x1122334455667788, try valueOf(&r, caller, "huge"));

    // a step, then out to the caller and over its line
    try testing.expectEqual(thread, (try r.go(.{ .over = .line })).step);
    try testing.expectEqual(mark("add_return"), (try r.at(thread)).line);
    _ = try r.go(.out);
    try testing.expectEqualStrings("values", (try r.at(thread)).name);
    _ = try r.go(.{ .over = .line });
    try testing.expectEqual(mark("values_after"), (try r.at(thread)).line);
    try testing.expect(try r.e.select(thread, 0));
    try testing.expectEqual(9, (try r.e.evaluate(a, "total") orelse return error.NoValue).int.value);
    try testing.expectEqual(1, (try r.e.evaluate(a, "total == 9 && grid[1][0] == 4") orelse return error.NoValue).int.value);
    try testing.expectEqual(null, try r.e.evaluate(a, "no_such_name"));

    const i = (try r.e.disassemble(a, (try r.at(thread)).instruction)) orelse return error.NoCode;
    try testing.expect(i.bytes.len != 0 and i.text.len != 0);
    const registers = try r.e.allRegisters(a);
    for (registers) |reg| {
        if (std.mem.eql(u8, reg.name, if (bits == .x64) "rip" else "eip")) break;
    } else return error.NoRegister;

    r.e.removeBreakpoint(bp.id);
    try testing.expectEqual(20, (try r.go(.go)).exited);
}

test "dbgeng: a line, its stack and values, steps, and the exit, 64 bits" {
    try runTo(.x64);
}

test "dbgeng: a line, its stack and values, steps, and the exit, 32 bits" {
    try runTo(.x86);
}

test "dbgeng: an exception, and what the program says" {
    var r: harness.Run = try .start(.x64, "crash");
    defer r.deinit();
    const x = (try r.go(.go)).exception;
    try testing.expectEqual(0xc0000005, x.code);
    try testing.expect(x.first_chance);
    try testing.expect(x.description.len != 0);
    try testing.expectEqual(mark("crash_write"), (try r.at(x.thread)).line);
    r.e.terminate();
}

test "dbgeng: breaking in, and what is written with OutputDebugString" {
    var r: harness.Run = try .start(.x64, "wait");
    defer r.deinit();
    const a = r.arena.allocator();
    const first = (try r.e.breakAtLine(a, harness.source, mark("wait_first"))) orelse return error.NoCode;
    const thread = (try r.go(.go)).breakpoint.thread;
    r.e.removeBreakpoint(first.id);
    try r.e.go(.go, null);
    try testing.expectEqual(Engine.Stop.running, try r.e.wait(a, 100));
    r.e.interrupt();
    try testing.expectEqual(thread, (try r.stop()).pause);
    const frames = try r.e.stack(thread);
    for (frames, 0..) |f, i| {
        if (!std.mem.eql(u8, f.name, "main")) continue;
        for (try r.e.variables(a, thread, @intCast(i))) |v| {
            if (!std.mem.eql(u8, v.name, "go_on")) continue;
            try testing.expectEqual(4, r.e.write(v.place.memory, &.{ 1, 0, 0, 0 }));
        }
    }
    try testing.expectEqual(21, (try r.go(.go)).exited);

    var says: harness.Run = try .start(.x64, "say");
    defer says.deinit();
    try testing.expectEqual(5, (try says.go(.go)).exited);
    const written = try says.pipe.take(says.arena.allocator());
    try testing.expect(std.mem.find(u8, written, "an error line") != null and std.mem.find(u8, written, "nothing in none") != null);
    try testing.expect(std.mem.find(u8, try says.e.output.take(says.arena.allocator()), "said once") != null);
}
