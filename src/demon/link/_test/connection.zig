//! A client and a host over connections on 127.0.0.1, the target a toy: one
//! process with a page of memory, whose runs end at once or once halted.

const std = @import("std");
const demon = @import("../../__root__.zig");
const handshake = @import("../handshake.zig");
const messages = @import("../messages.zig");
const Client = @import("../Client.zig");
const Host = @import("../Host.zig");
const Server = @import("../Server.zig");
const RegBlock = @import("../../../arch/x64/__root__.zig").RegBlock;

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Handle = demon.Handle;

const process: Handle = .{ .index = 1, .gen = 1 };
const thread: Handle = .{ .index = 2, .gen = 1 };
const base = 0x10000;
/// A trap where the toy runs until it is halted.
const for_ever = 0xffff;

const Toy = struct {
    server: ?*Server = null,
    mem: [0x90000]u8 = undefined,
    regs: RegBlock = .{ .rip = 0x100 },
    halted: Io.Event = .unset,
    running: Io.Event = .unset,
    begun: u32 = 0,
    ended: u32 = 0,

    fn of(ctx: *anyopaque) *Toy {
        return @ptrCast(@alignCast(ctx));
    }
    fn begin(ctx: *anyopaque, server: *Server) void {
        of(ctx).server = server;
        of(ctx).begun += 1;
    }
    fn end(ctx: *anyopaque) void {
        of(ctx).server = null;
        of(ctx).ended += 1;
    }
    fn launch(_: *anyopaque, arena: Allocator, p: messages.Launch) Allocator.Error!Server.Launched {
        if (std.mem.eql(u8, p.cmd_line[0], "none")) return .{ .refused = try arena.print("no {s}\x07", .{p.cmd_line[0]}) };
        return .{ .pid = 42 };
    }
    fn attach(_: *anyopaque, _: Allocator, pid: u32) Allocator.Error!?[]const u8 {
        return if (pid == 42) null else "it does not run";
    }
    fn kill(_: *anyopaque, p: Handle, code: u32) bool {
        return p.eql(process) and code == 3;
    }
    fn detach(_: *anyopaque, p: Handle) Allocator.Error!bool {
        return p.eql(process);
    }
    fn run(ctx: *anyopaque, arena: Allocator, ctrls: demon.RunCtrls) Allocator.Error![]demon.Event {
        const t = of(ctx);
        if (ctrls.traps.len != 0 and ctrls.traps[0].vaddr == for_ever) {
            t.running.set(testing.io);
            t.halted.waitUncancelable(testing.io);
            return arena.dupe(demon.Event, &.{.{ .kind = .halt, .process = process }});
        }
        if (t.server) |s| s.output(42, "before\n");
        t.regs.rip += 1;
        return arena.dupe(demon.Event, &.{ .{ .kind = .debug_string, .string = "said" }, .{ .kind = .breakpoint, .process = process, .thread = thread, .instruction_pointer = t.regs.rip } });
    }
    fn halt(ctx: *anyopaque) void {
        of(ctx).halted.set(testing.io);
    }
    fn part(t: *Toy, p: Handle, vaddr: u64, len: usize) []u8 {
        if (!p.eql(process) or vaddr < base or vaddr - base > t.mem.len) return &.{};
        const rest = t.mem[@intCast(vaddr - base)..];
        return rest[0..@min(len, rest.len)];
    }
    fn read(ctx: *anyopaque, p: Handle, vaddr: u64, dst: []u8) u64 {
        const src = of(ctx).part(p, vaddr, dst.len);
        @memcpy(dst[0..src.len], src);
        return src.len;
    }
    fn write(ctx: *anyopaque, p: Handle, vaddr: u64, src: []const u8) bool {
        const dst = of(ctx).part(p, vaddr, src.len);
        if (dst.len != src.len) return false;
        @memcpy(dst, src);
        return true;
    }
    fn nextReadable(_: *anyopaque, _: Handle, vaddr: u64) ?demon.Range {
        // one before what was asked for is no answer
        if (vaddr == 1) return .{ .min = 0, .max = 5 };
        return if (vaddr < base) .{ .min = base, .max = base + 0x90000 } else null;
    }
    fn readRegs(ctx: *anyopaque, t: Handle, dst: *RegBlock) Allocator.Error!bool {
        if (!t.eql(thread)) return false;
        dst.* = of(ctx).regs;
        return true;
    }
    fn writeRegs(ctx: *anyopaque, t: Handle, src: *const RegBlock) Allocator.Error!bool {
        if (!t.eql(thread)) return false;
        of(ctx).regs = src.*;
        return true;
    }
    fn tls(_: *anyopaque, t: Handle, _: Handle) ?u64 {
        return if (t.eql(thread)) 0x7000 else null;
    }
    fn processes(_: *anyopaque, _: Allocator) Allocator.Error![]const demon.ProcessInfo {
        return &.{.{ .name = "toy.exe", .pid = 42 }};
    }
    fn target(t: *Toy) Server.Target {
        return .{ .ctx = t, .begin = begin, .end = end, .launch = launch, .attach = attach, .kill = kill, .detach = detach, .run = run, .halt = halt, .read = read, .write = write, .nextReadable = nextReadable, .readRegs = readRegs, .writeRegs = writeRegs, .moduleTlsVaddr = tls, .processes = processes };
    }
};

/// A host on a thread of its own, and what it said.
const Stub = struct {
    toy: Toy = .{},
    host: Host = undefined,
    secret: handshake.Secret = undefined,
    thread: std.Thread = undefined,
    end: Host.End = .failed,
    mutex: Io.Mutex = .init,
    came: Io.Condition = .init,
    log: std.ArrayList(Host.Said) = .empty,

    fn start(s: *Stub, opts: Host.Options) !void {
        for (&s.toy.mem, 0..) |*b, i| b.* = @truncate(i *% 7);
        s.secret = try .make(testing.io);
        s.host = try .init(testing.allocator, testing.io, 0, s.secret, "0.1.0", s.toy.target(), .{ .ctx = s, .said = said }, opts);
        s.thread = try .spawn(.{}, runHost, .{s});
    }
    fn runHost(s: *Stub) void {
        s.end = s.host.run();
    }
    fn said(ctx: *anyopaque, x: Host.Said) void {
        const s: *Stub = @ptrCast(@alignCast(ctx));
        s.mutex.lockUncancelable(testing.io);
        defer s.mutex.unlock(testing.io);
        s.log.append(testing.allocator, x) catch {};
        s.came.broadcast(testing.io);
    }
    /// Waits until the host has said `n` things; the last of them.
    fn wait(s: *Stub, n: usize) Host.Said {
        s.mutex.lockUncancelable(testing.io);
        defer s.mutex.unlock(testing.io);
        while (s.log.items.len < n) s.came.waitUncancelable(testing.io, &s.mutex);
        return s.log.items[n - 1];
    }
    fn finish(s: *Stub) Host.End {
        s.host.stop();
        return s.join();
    }
    fn join(s: *Stub) Host.End {
        s.thread.join();
        s.host.deinit();
        s.log.deinit(testing.allocator);
        return s.end;
    }
    fn open(s: *Stub, secret: *const handshake.Secret, heard: *Heard, opts: Client.Options) Client.OpenError!*Client {
        var about: handshake.About = .{};
        return Client.open(testing.allocator, testing.io, s.host.listener.socket.address, secret, "0.1.0", .{ .ctx = heard, .output = Heard.output, .lost = Heard.lostNow }, opts, &about);
    }
    fn raw(s: *Stub) !Io.net.Stream {
        return s.host.listener.socket.address.connect(testing.io, .{ .mode = .stream });
    }
};

const Heard = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,
    lost: Io.Event = .unset,

    fn lostNow(ctx: *anyopaque) void {
        const h: *Heard = @ptrCast(@alignCast(ctx));
        h.lost.set(testing.io);
    }
    fn output(ctx: *anyopaque, pid: u32, bytes: []const u8) void {
        const h: *Heard = @ptrCast(@alignCast(ctx));
        if (pid != 42 or bytes.len > h.buf.len - h.len) return;
        @memcpy(h.buf[h.len..][0..bytes.len], bytes);
        h.len += bytes.len;
    }
};

test "demon link: a target is debugged through a connection" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var s: Stub = .{};
    try s.start(.{});
    var ended = false;
    defer if (!ended) {
        _ = s.finish();
    };
    var heard: Heard = .{};
    const c = try s.open(&s.secret, &heard, .{});
    {
        defer c.close();
        try testing.expectEqualStrings("0.1.0", s.wait(1).connected.versionText());
        try testing.expectEqual(42, (try c.launch(arena, .{ .cmd_line = &.{"toy"} })).pid);
        try testing.expectEqualStrings("no none ", (try c.launch(arena, .{ .cmd_line = &.{"none"} })).refused);
        try testing.expectEqual(null, try c.attach(arena, 42));
        try testing.expectEqualStrings("it does not run", (try c.attach(arena, 7)) orelse "");

        const events = try c.run(arena, .{});
        // what it wrote came before its events
        try testing.expectEqualStrings("before\n", heard.buf[0..heard.len]);
        try testing.expectEqual(2, events.len);
        try testing.expectEqualStrings("said", events[0].string);
        try testing.expectEqual(0x101, events[1].instruction_pointer);
        var b: RegBlock = .{};
        try testing.expect(try c.readRegs(thread, &b));
        try testing.expectEqual(0x101, b.rip);
        b.rip = 0x200;
        try testing.expect(try c.writeRegs(thread, &b));
        try testing.expect(try c.readRegs(thread, &b));
        try testing.expectEqual(0x200, b.rip);
        try testing.expect(!try c.readRegs(process, &b));

        // in several parts, and as far as it goes
        const all = try arena.alloc(u8, s.toy.mem.len + 100);
        try testing.expectEqual(s.toy.mem.len, try c.read(process, base, all));
        try testing.expectEqualSlices(u8, &s.toy.mem, all[0..s.toy.mem.len]);
        try testing.expectEqual(0, try c.read(thread, base, all));
        try testing.expect(try c.write(process, base + 5, "abc"));
        try testing.expectEqualStrings("abc", s.toy.mem[5..8]);
        try testing.expect(!try c.write(process, 5, "abc"));
        try testing.expectEqual(base, (try c.nextReadable(process, 0) orelse return error.NoRange).min);
        try testing.expectEqual(null, try c.nextReadable(process, base));
        try testing.expectEqual(0x7000, try c.moduleTlsVaddr(thread, process));
        try testing.expectEqual(null, try c.moduleTlsVaddr(process, process));
        const list = try c.processes(arena);
        try testing.expectEqualStrings("toy.exe", list[0].name);
        try testing.expect(try c.kill(process, 3));
        try testing.expect(!try c.kill(thread, 3));
        try testing.expect(try c.detach(process));
    }
    try testing.expectEqual(.closed, s.wait(2).disconnected);
    try testing.expectEqual(1, s.toy.ended);
    // and the next one
    const again = try s.open(&s.secret, &heard, .{});
    // an answer that would have a search go backward is none
    try testing.expectError(error.ConnectionLost, again.nextReadable(process, 1));
    again.close();
    ended = true;
    try testing.expectEqual(.stopped, s.finish());
    try testing.expectEqual(2, s.toy.ended);
}

fn runForEver(c: *Client, result: *Client.Error![]demon.Event, arena: Allocator) void {
    result.* = c.run(arena, .{ .traps = &.{.{ .process = process, .vaddr = for_ever }} });
}

test "demon link: a run is halted, and ends with the connection" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var s: Stub = .{};
    try s.start(.{});
    defer _ = s.finish();
    var heard: Heard = .{};
    const c = try s.open(&s.secret, &heard, .{});
    var result: Client.Error![]demon.Event = &.{};
    var t: std.Thread = try .spawn(.{}, runForEver, .{ c, &result, state.allocator() });
    s.toy.running.waitUncancelable(testing.io);
    try testing.expect(c.halt());
    t.join();
    try testing.expectEqual(.halt, (try result)[0].kind);

    // nobody is there to halt this one
    s.toy.halted = .unset;
    s.toy.running = .unset;
    t = try .spawn(.{}, runForEver, .{ c, &result, state.allocator() });
    s.toy.running.waitUncancelable(testing.io);
    c.link.cut();
    t.join();
    try testing.expectError(error.ConnectionLost, result);
    try testing.expect(c.isLost());
    heard.lost.waitUncancelable(testing.io);
    c.close();
    try testing.expectEqual(.closed, s.wait(2).disconnected);
    try testing.expectEqual(1, s.toy.ended);
}

test "demon link: a wrong secret is told, and too many end the host" {
    var s: Stub = .{};
    try s.start(.{ .max_wrong = 3 });
    var heard: Heard = .{};
    const wrong: handshake.Secret = .{ .bytes = @splat(1) };
    for (1..4) |n| {
        try testing.expectError(error.WrongSecret, s.open(&wrong, &heard, .{}));
        try testing.expectEqual(n, s.wait(n).wrong_secret);
    }
    try testing.expectEqual(.too_many_wrong, s.join());
    try testing.expectEqual(0, s.toy.begun);
}

test "demon link: one debugger at a time" {
    var s: Stub = .{};
    try s.start(.{});
    defer _ = s.finish();
    var heard: Heard = .{};
    const c = try s.open(&s.secret, &heard, .{});
    try testing.expectError(error.Busy, s.open(&s.secret, &heard, .{}));
    try testing.expect(s.wait(2) == .second);
    try testing.expect(try c.kill(process, 3));
    c.close();
    // one that comes back at once finds no other there
    for (0..20) |_| (try s.open(&s.secret, &heard, .{})).close();
}

test "demon link: strangers are sent away without a word of theirs taken" {
    var s: Stub = .{};
    try s.start(.{ .proof_ms = 200 });
    defer _ = s.finish();
    const io = testing.io;
    // one that says something else, one that says too little, one nothing
    for ([_][]const u8{ "GET / HTTP/1.1\r\n" ++ @as([200]u8, @splat('x')), "rstd-dmn", "" }, 1..) |text, n| {
        const stream = try s.raw();
        defer stream.close(io);
        var out = stream.writer(io, &.{});
        out.interface.writeAll(text) catch {};
        try testing.expect(s.wait(n) == .stranger);
    }
    try testing.expectEqual(0, s.toy.begun);
    // a debugger that finds something else
    var other = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{});
    defer other.deinit(io);
    var heard: Heard = .{};
    var about: handshake.About = .{};
    try testing.expectError(error.NoAnswer, Client.open(testing.allocator, io, other.socket.address, &s.secret, "", .{ .ctx = &heard, .output = Heard.output }, .{ .open_ms = 200 }, &about));
}

/// Lets a debugger in by hand: a stream after the handshake.
fn letIn(s: *Stub) !Io.net.Stream {
    const io = testing.io;
    const stream = try s.raw();
    errdefer stream.close(io);
    var in = stream.reader(io, &.{});
    var out = stream.writer(io, &.{});
    var hello: [handshake.hello_size]u8 = undefined;
    try in.interface.readSliceAll(&hello);
    const proof = handshake.makeProof(&s.secret, .init("test"), &hello, &@splat(9));
    try out.interface.writeAll(&proof);
    var welcome: [handshake.welcome_size]u8 = undefined;
    try in.interface.readSliceAll(&welcome);
    try testing.expectEqual(.welcome, handshake.readWelcome(&s.secret, &hello, &proof, &welcome));
    return stream;
}

test "demon link: what is no message, and silence, end a connection" {
    var s: Stub = .{};
    try s.start(.{ .link = .{ .beat_ms = 50, .silence_ms = 300 } });
    defer _ = s.finish();
    const io = testing.io;
    const bad = [_][]const u8{
        // no such kind, one of the stub's own, a body too long, a kill
        // without its handle, a read of more than there may be
        "\x00\x00\x00\x00\x01\x00\x00\x00\x63",
        "\x00\x00\x00\x00\x01\x00\x00\x00\x20",
        "\xff\xff\xff\xff\x01\x00\x00\x00\x06",
        "\x02\x00\x00\x00\x01\x00\x00\x00\x03ab",
        "\x14\x00\x00\x00\x01\x00\x00\x00\x06" ++ "\x01\x00\x00\x00\x01\x00\x00\x00" ++ "\x00\x00\x01\x00\x00\x00\x00\x00" ++ "\xff\xff\xff\x7f",
    };
    for (bad, 0..) |bytes, i| {
        const stream = try letIn(&s);
        defer stream.close(io);
        var out = stream.writer(io, &.{});
        try out.interface.writeAll(bytes);
        const why = s.wait(2 * i + 2).disconnected;
        // the last two are found on the thread that answers, which cuts it
        try testing.expectEqual(if (i < 1 or i == 2) Server.End.bad_message else .closed, why);
    }
    const quiet = try letIn(&s);
    defer quiet.close(io);
    try testing.expectEqual(.silent, s.wait(2 * bad.len + 2).disconnected);
    try testing.expectEqual(s.toy.begun, s.toy.ended);
    // and both ends of a good one say that they are there
    var heard: Heard = .{};
    const c = try s.open(&s.secret, &heard, .{ .link = .{ .beat_ms = 50, .silence_ms = 300 } });
    defer c.close();
    try Io.sleep(io, .fromMilliseconds(700), .awake);
    try testing.expect(try c.kill(process, 3));
}
