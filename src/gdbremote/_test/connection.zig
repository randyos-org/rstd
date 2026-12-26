//! A client and a server over a connection on 127.0.0.1, the target a toy:
//! two threads, a few pages, a program counter that moves by one a step.

const std = @import("std");
const Client = @import("../Client.zig");
const Server = @import("../Server.zig");
const stop = @import("../stop.zig");
const RegBlock = @import("../../arch/x64/__root__.zig").RegBlock;

const testing = std.testing;
const net = std.Io.net;

const Toy = struct {
    regs: [2][24]u8 = @splat(@splat(0)),
    mem: [0x2000]u8 = undefined,
    trap: ?u64 = null,

    const base = 0x10000;
    const end_of_program = 0x500;
    const xml =
        \\<?xml version="1.0"?><target><architecture>i386:x86-64</architecture><feature name="org.gnu.gdb.i386.core">
        \\<reg name="rip" bitsize="64"/><reg name="rsp" bitsize="64"/><reg name="cr3" bitsize="64"/></feature></target>
    ;

    fn of(ctx: *anyopaque) *Toy {
        return @ptrCast(@alignCast(ctx));
    }
    fn rip(t: *Toy, thread: u64) *align(1) u64 {
        return std.mem.bytesAsValue(u64, t.regs[@intCast(thread - 1)][0..8]);
    }
    fn threads(_: *anyopaque) []const u64 {
        return &.{ 1, 2 };
    }
    fn readRegs(ctx: *anyopaque, thread: u64, dst: []u8) ?usize {
        @memcpy(dst[0..24], &of(ctx).regs[@intCast(thread - 1)]);
        return 24;
    }
    fn writeRegs(ctx: *anyopaque, thread: u64, src: []const u8) bool {
        if (src.len != 24) return false;
        @memcpy(&of(ctx).regs[@intCast(thread - 1)], src);
        return true;
    }
    fn part(t: *Toy, addr: u64, len: usize) ?[]u8 {
        if (addr < base or addr - base > t.mem.len or len > t.mem.len - (addr - base)) return null;
        return t.mem[@intCast(addr - base)..][0..len];
    }
    fn readMemory(ctx: *anyopaque, addr: u64, dst: []u8) bool {
        @memcpy(dst, of(ctx).part(addr, dst.len) orelse return false);
        return true;
    }
    fn writeMemory(ctx: *anyopaque, addr: u64, src: []const u8) bool {
        @memcpy(of(ctx).part(addr, src.len) orelse return false, src);
        return true;
    }
    fn setTrap(ctx: *anyopaque, kind: Client.TrapKind, in: bool, addr: u64, _: u64) bool {
        if (kind != .software) return false;
        of(ctx).trap = if (in) addr else null;
        return true;
    }
    fn go(ctx: *anyopaque, actions: []const Server.Action) Server.Resumed {
        const t = of(ctx);
        const a = actions[0];
        const thread = a.thread orelse 1;
        const pc = t.rip(thread);
        switch (a.do) {
            .step => {
                pc.* += 1;
                return .{ .stopped = .{ .thread = thread } };
            },
            .step_range => |r| while (pc.* >= r.start and pc.* < r.end) {
                pc.* += 1;
            },
            .go, .go_with => {
                const at = t.trap orelse return .runs;
                if (at == end_of_program) return .{ .exited = 7 };
                pc.* = at;
                return .{ .stopped = .{ .thread = thread, .reason = .software_breakpoint } };
            },
        }
        return .{ .stopped = .{ .thread = thread } };
    }
    fn halt(_: *anyopaque) Server.Stop {
        return .{ .signal = .int, .thread = 2 };
    }
    fn target(t: *Toy) Server.Target {
        return .{ .ctx = t, .description = xml, .threads = threads, .readRegs = readRegs, .writeRegs = writeRegs, .readMemory = readMemory, .writeMemory = writeMemory, .trap = setTrap, .resumeWith = go, .interrupt = halt };
    }
};

const Pair = struct {
    toy: Toy = .{},
    listener: net.Server = undefined,
    stream: net.Stream = undefined,
    in_buf: [512]u8 = undefined,
    out_buf: [512]u8 = undefined,
    in: net.Stream.Reader = undefined,
    out: net.Stream.Writer = undefined,
    thread: std.Thread = undefined,
    client: *Client = undefined,
    opts: Server.Options = undefined,
    end: anyerror!Server.End = error.NotEnded,

    fn start(p: *Pair, opts: Server.Options) !void {
        const io = testing.io;
        for (&p.toy.mem, 0..) |*b, i| b.* = @truncate(i *% 7);
        p.toy.rip(1).* = 0x100;
        p.toy.rip(2).* = 0x200;
        p.opts = opts;
        const address = try net.IpAddress.parseIp4("127.0.0.1", 0);
        p.listener = try address.listen(io, .{});
        errdefer p.listener.deinit(io);
        p.thread = try .spawn(.{}, serve, .{p});
        p.stream = try p.listener.socket.address.connect(io, .{ .mode = .stream });
        p.in = p.stream.reader(io, &p.in_buf);
        p.out = p.stream.writer(io, &p.out_buf);
        p.client = try .init(testing.allocator, io, &p.in.interface, &p.out.interface, .{ .timeout_ms = 10_000 });
    }

    fn serve(p: *Pair) void {
        p.end = p.serveOne();
    }

    fn serveOne(p: *Pair) !Server.End {
        const io = testing.io;
        const stream = try p.listener.accept(io);
        defer stream.close(io);
        var in_buf: [512]u8 = undefined;
        var out_buf: [512]u8 = undefined;
        var in = stream.reader(io, &in_buf);
        var out = stream.writer(io, &out_buf);
        var s: Server = .{ .gpa = testing.allocator, .in = &in.interface, .out = &out.interface, .target = p.toy.target(), .opts = p.opts };
        return s.serve();
    }

    fn finish(p: *Pair) !Server.End {
        const io = testing.io;
        p.stream.shutdown(io, .both) catch {};
        p.client.deinit();
        p.thread.join();
        p.stream.close(io);
        p.listener.deinit(io);
        return p.end;
    }
};

fn session(opts: Server.Options) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var p: Pair = .{};
    try p.start(opts);
    var ended = false;
    defer if (!ended) {
        _ = p.finish() catch {};
    };
    const c = p.client;
    const first = try c.connect(arena);
    try testing.expectEqual(stop.Signal.trap, first.stopped.signal);
    try testing.expectEqual(opts.no_ack, c.features.no_ack);
    try testing.expectEqual(opts.multiprocess, c.features.multiprocess);
    try testing.expectEqualStrings("i386:x86-64", c.description.architecture);

    const threads = try c.threads(arena);
    try testing.expectEqual(2, threads.len);
    try testing.expectEqual(2, threads[1].tid);
    const one, const two = .{ threads[0], threads[1] };
    var b: RegBlock = .{};
    try c.readRegs(two, &b);
    try testing.expectEqual(0x200, b.rip);
    b.rip = 0x210;
    std.mem.writeInt(u64, p.toy.regs[1][16..24], 0x1000, .little);
    try c.writeRegs(two, &b);
    try testing.expectEqual(0x210, p.toy.rip(2).*);
    try testing.expectEqual(0x1000, std.mem.readInt(u64, p.toy.regs[1][16..24], .little));

    // more than one packet, and up to what does not read
    var mem: [0x2100]u8 = undefined;
    try testing.expectEqual(0x2000, try c.readMemory(null, Toy.base, &mem));
    try testing.expectEqualSlices(u8, &p.toy.mem, mem[0..0x2000]);
    try testing.expectEqual(0, try c.readMemory(one, 0x5000, mem[0..8]));
    var big: [0x300]u8 = @splat(0x23);
    try c.writeMemory(null, Toy.base + 0x10, &big);
    try testing.expectEqualSlices(u8, &big, p.toy.mem[0x10..0x310]);
    try testing.expectError(error.Refused, c.writeMemory(null, 0, "a"));
    try testing.expectError(error.Unsupported, c.threadInfo(arena, one));

    try c.resumeWith(&.{.{ .do = .step, .thread = two }});
    const stepped = (try c.waitStop(arena, 10_000)).?;
    try testing.expectEqual(2, stepped.stopped.thread.?.tid);
    b = .{};
    try testing.expectEqual(opts.stop_regs.len, c.takeRegs(stepped, &b));
    if (opts.stop_regs.len != 0) try testing.expectEqual(0x211, b.rip);
    try c.readRegs(two, &b);
    try testing.expectEqual(0x211, b.rip);
    try c.resumeWith(&.{.{ .do = .{ .step_range = .{ .start = 0x100, .end = 0x140 } }, .thread = one }});
    _ = (try c.waitStop(arena, 10_000)).?;
    try testing.expectEqual(0x140, p.toy.rip(1).*);

    try testing.expectError(error.Refused, c.trap(.write, true, 0x180, 8));
    try c.trap(.software, true, 0x180, 1);
    try c.resumeWith(&.{.{ .do = .go }});
    const hit = (try c.waitStop(arena, 10_000)).?;
    try testing.expectEqual(.software_breakpoint, std.meta.activeTag(hit.stopped.reason));
    try c.trap(.software, false, 0x180, 1);

    // it runs on: nothing is asked of it, until it is interrupted
    try c.resumeWith(&.{ .{ .do = .{ .go_with = 5 }, .thread = one }, .{ .do = .go } });
    try testing.expectError(error.Running, c.threads(arena));
    try testing.expectEqual(null, try c.waitStop(arena, 20));
    try c.interrupt();
    try testing.expectEqual(stop.Signal.int, (try c.waitStop(arena, 10_000)).?.stopped.signal);

    try c.trap(.software, true, Toy.end_of_program, 1);
    try c.resumeWith(&.{.{ .do = .go }});
    try testing.expectEqual(7, (try c.waitStop(arena, 10_000)).?.exited.code);
    try c.detach(if (opts.multiprocess) 1 else null);
    ended = true;
    try testing.expectEqual(Server.End.detached, try p.finish());
}

test "gdbremote connection: a session with a stub that does little" {
    try session(.{ .packet_size = 200, .no_ack = false });
}

test "gdbremote connection: a session with a stub that does more" {
    try session(.{ .no_ack = true, .multiprocess = true, .binary_read = true, .stop_regs = &.{.{ .number = 0, .offset = 0, .size = 8 }} });
}

test "gdbremote connection: a stub that is gone" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var p: Pair = .{};
    try p.start(.{});
    var ended = false;
    defer if (!ended) {
        _ = p.finish() catch {};
    };
    _ = try p.client.connect(state.allocator());
    try p.client.kill();
    try testing.expectError(error.ConnectionLost, p.client.threads(state.allocator()));
    try testing.expect(p.client.isLost());
    ended = true;
    try testing.expectEqual(Server.End.killed, try p.finish());
}

test "gdbremote connection: a stub that says nothing" {
    // read by nobody and never answered: the client gives up by itself
    var in: Silent = .{};
    in.interface.buffer = &in.buffer;
    var buf: [64]u8 = undefined;
    var out: std.Io.Writer.Discarding = .init(&buf);
    const c: *Client = try .init(testing.allocator, testing.io, &in.interface, &out.writer, .{ .timeout_ms = 20 });
    defer c.deinit();
    defer in.ended.set(testing.io);
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expectError(error.ConnectionLost, c.connect(state.allocator()));
}

/// A stream that gives nothing until it is ended.
const Silent = struct {
    ended: std.Io.Event = .unset,
    buffer: [1]u8 = undefined,
    interface: std.Io.Reader = .{ .vtable = &.{ .stream = stream }, .buffer = &.{}, .seek = 0, .end = 0 },

    fn stream(r: *std.Io.Reader, _: *std.Io.Writer, _: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const s: *Silent = @fieldParentPtr("interface", r);
        s.ended.waitUncancelable(testing.io);
        return error.EndOfStream;
    }
};
