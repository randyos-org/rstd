//! The adapter's other starts: attached to a program that runs, of 64 and
//! of 32 bits, on a crash dump, and with the symbols in a store.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("../Engine.zig");
const harness = @import("harness.zig");
const Session = @import("Session.zig");

const testing = std.testing;
const mark = harness.mark;
const gpa = testing.allocator;
const io = testing.io;

fn attached(bits: harness.Bits) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const program = try harness.program(arena.allocator(), bits);
    var child = try std.process.spawn(io, .{ .argv = &.{ program, "wait" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .create_no_window = true });
    defer child.kill(io);
    const pid = win32.kernel32.GetProcessId(child.id orelse return error.NoProcess);
    // into its loop
    win32.kernel32.Sleep(300);
    {
        var s: Session = undefined;
        try s.start(.{});
        defer s.end(true);
        _ = try s.ask(s.client.attach(gpa, .{ .pid = pid }));
        try s.until(.initialized);
        const set = (try s.ask(s.client.setBreakpoints(gpa, harness.source, &.{.{ .line = mark("wait_round") }}))).breakpoints;
        try testing.expect(set[0].verified);
        _ = try s.ask(s.client.configurationDone(gpa));
        const st = try s.until(.stopped);
        try testing.expectEqual(.breakpoint, st.reason);
        const frames = try s.frames(st.thread orelse return error.NoThread);
        try testing.expectEqualStrings("main", frames[0].name);
        try testing.expect(std.mem.endsWith(u8, try s.value(frames[0].id, "what"), " \"wait\""));
        _ = try s.ask(s.client.setExpression(gpa, "go_on", "1", frames[0].id));
    }
    // let go at the breakpoint, it goes on by itself
    try testing.expectEqual(std.process.Child.Term{ .exited = 21 }, try child.wait(io));
}

/// Halted, the program's own thread is shown, not Windows's that breaks in.
fn halted(bits: harness.Bits) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const program = try harness.program(arena.allocator(), bits);
    var child = try std.process.spawn(io, .{ .argv = &.{ program, "wait" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .create_no_window = true });
    defer child.kill(io);
    const pid = win32.kernel32.GetProcessId(child.id orelse return error.NoProcess);
    win32.kernel32.Sleep(300);
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(true);
    _ = try s.ask(s.client.attach(gpa, .{ .pid = pid }));
    try s.until(.initialized);
    _ = try s.ask(s.client.configurationDone(gpa));
    const running = (try s.ask(s.client.threads(gpa))).threads;
    win32.kernel32.Sleep(300);
    _ = try s.ask(s.client.pause(gpa, running[0].id));
    const st = try s.until(.stopped);
    try testing.expectEqual(.pause, st.reason);
    for (try s.frames(st.thread orelse return error.NoThread)) |f| {
        if (std.mem.eql(u8, f.name, "main")) return;
    }
    return error.NoMain;
}

test "dbgeng adapter: attached to and halted, 64 bits" {
    try halted(.x64);
}

test "dbgeng adapter: attached to and halted, 32 bits" {
    try halted(.x86);
}

test "dbgeng adapter: attached to a program that runs, 64 bits" {
    try attached(.x64);
}

test "dbgeng adapter: attached to a program that runs, 32 bits" {
    try attached(.x86);
}

fn writeDump(r: *harness.Run, a: std.mem.Allocator, path: []const u8) !void {
    const command = try std.unicode.utf8ToUtf16LeAllocZ(a, try a.print(".dump /ma \"{s}\"", .{path}));
    try r.e.check(r.e.control.ExecuteWide(win32.system.diagnostics.debug.DEBUG_OUTCTL_IGNORE, command, win32.system.diagnostics.debug.DEBUG_EXECUTE_NOT_LOGGED));
}

/// A dump of a program that waits: its thread is in Windows.
fn waited(bits: harness.Bits) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.Io.Dir.path.join(a, &.{ try tmp.dir.realPathFileAlloc(io, ".", a), "wait.dmp" });
    {
        var r: harness.Run = try .start(bits, "wait");
        defer r.deinit();
        try r.e.go(.go, null);
        _ = try r.e.wait(a, 300);
        r.e.interrupt();
        if (try r.e.wait(a, 10_000) != .pause) return error.NoPause;
        try writeDump(&r, a, path);
    }
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    _ = try s.ask(s.client.launch(gpa, .{ .dumpPath = path }));
    try s.until(.initialized);
    _ = try s.ask(s.client.configurationDone(gpa));
    _ = try s.until(.stopped);
    for ((try s.ask(s.client.threads(gpa))).threads) |t| for (try s.frames(t.id)) |f| {
        // Windows's own functions have names too
        try testing.expect(!std.mem.startsWith(u8, f.name, "0x"));
        if (!std.mem.eql(u8, f.name, "main")) continue;
        return testing.expect(std.mem.endsWith(u8, try s.value(f.id, "what"), " \"wait\""));
    };
    return error.NoMain;
}

test "dbgeng adapter: a dump of a program that waits, 64 bits" {
    try waited(.x64);
}

test "dbgeng adapter: a dump of a program that waits, 32 bits" {
    try waited(.x86);
}

fn dumped(bits: harness.Bits) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.Io.Dir.path.join(a, &.{ try tmp.dir.realPathFileAlloc(io, ".", a), "crash.dmp" });
    {
        var r: harness.Run = try .start(bits, "crash");
        defer r.deinit();
        if (try r.go(.go) != .exception) return error.NoCrash;
        try writeDump(&r, a, path);
    }
    var s: Session = undefined;
    try s.start(.{});
    defer s.end(false);
    _ = try s.ask(s.client.launch(gpa, .{ .dumpPath = path }));
    try s.until(.initialized);
    _ = try s.ask(s.client.configurationDone(gpa));
    const st = try s.until(.stopped);
    try testing.expectEqual(.exception, st.reason);
    try testing.expect(std.mem.find(u8, st.text orelse "", "c0000005") != null);
    const thread = st.thread orelse return error.NoThread;
    const frames = try s.frames(thread);
    try testing.expectEqual(mark("crash_write"), frames[0].line);
    try testing.expectEqualStrings("0x0", (try s.value(frames[0].id, "where"))[0..3]);
    try testing.expectEqualStrings("2", try s.value(frames[1].id, "argc"));
    // nothing in it runs
    _ = try s.refused(s.client.continueRun(gpa, thread, false));
}

test "dbgeng adapter: a crash dump, 64 bits" {
    try dumped(.x64);
}

test "dbgeng adapter: a crash dump, 32 bits" {
    try dumped(.x86);
}

test "dbgeng adapter: symbols from a store" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const from = try harness.program(a, .x64);
    const image = try std.Io.Dir.cwd().readFileAlloc(io, from, a, .limited(16 << 20));
    const at = std.mem.find(u8, image, "RSDS") orelse return error.NoSymbolRecord;
    const guid = std.mem.bytesToValue(win32.zig.Guid, image[at + 4 ..][0..16]);
    const age = std.mem.readInt(u32, image[at + 20 ..][0..4], .little);
    // the PDB it was built with is not to be found where the image says
    if (image[at + 25] == ':') image[at + 24] = '?';
    const name = "dbgeng-debuggee.pdb";
    try testing.expect(std.mem.endsWith(u8, std.mem.sliceTo(image[at + 24 ..], 0), name));
    try tmp.dir.writeFile(io, .{ .sub_path = "moved.exe", .data = image });
    const folder = try a.print("store/{s}/{X:0>8}{X:0>4}{X:0>4}{X}{X}", .{ name, guid.Ints.a, guid.Ints.b, guid.Ints.c, guid.Ints.d, age });
    try tmp.dir.createDirPath(io, folder);
    const pdb = try a.print("{s}pdb", .{from[0 .. from.len - "exe".len]});
    try std.Io.Dir.cwd().copyFile(pdb, tmp.dir, try a.print("{s}/{s}", .{ folder, name }), io, .{});

    const here = try tmp.dir.realPathFileAlloc(io, ".", a);
    const store = try std.Io.Dir.path.join(a, &.{ here, "store" });
    for ([_]Engine.SymbolFolders{ .{}, .{ .stores = &.{store} } }, [_]bool{ false, true }) |symbols, there| {
        var s: Session = undefined;
        try s.start(symbols);
        defer s.end(false);
        _ = try s.ask(s.client.launch(gpa, .{ .program = try std.Io.Dir.path.join(a, &.{ here, "moved.exe" }), .args = [_][]const u8{"values"} }));
        try s.until(.initialized);
        const set = (try s.ask(s.client.setBreakpoints(gpa, harness.source, &.{.{ .line = mark("values_after") }}))).breakpoints;
        try testing.expectEqual(there, set[0].verified);
    }
}
