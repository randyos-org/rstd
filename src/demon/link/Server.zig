//! The stub's end of one connection, after the handshake: the requests are
//! read by the link's task and answered in order on a thread of their own,
//! which alone controls the target, as `rstd.demon.Demon` wants it. A halt
//! goes past them. When the connection ends, for whatever reason, the target
//! is halted and told to end what it holds.

const std = @import("std");
const codec = @import("codec.zig");
const demon = @import("../__root__.zig");
const messages = @import("messages.zig");
const Link = @import("Link.zig");
const RegBlock = @import("../../arch/x64/__root__.zig").RegBlock;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Handle = demon.Handle;
const Server = @This();

pub const Launched = union(enum) { pid: u32, refused: []const u8 };

/// What is debugged. All but `halt` is called on the control thread; what is
/// refused is so with a reason, a constant or in the arena.
pub const Target = struct {
    ctx: *anyopaque,
    /// The first call, for a connection; `server` takes the programs' output
    /// until `end` returns.
    begin: *const fn (ctx: *anyopaque, server: *Server) void,
    /// The last: the programs started are ended, those attached to let go.
    end: *const fn (ctx: *anyopaque) void,
    launch: *const fn (ctx: *anyopaque, arena: Allocator, params: messages.Launch) Allocator.Error!Launched,
    attach: *const fn (ctx: *anyopaque, arena: Allocator, pid: u32) Allocator.Error!?[]const u8,
    kill: *const fn (ctx: *anyopaque, process: Handle, exit_code: u32) bool,
    detach: *const fn (ctx: *anyopaque, process: Handle) Allocator.Error!bool,
    /// Output of before the events is to be sent before it returns.
    run: *const fn (ctx: *anyopaque, arena: Allocator, ctrls: demon.RunCtrls) Allocator.Error![]demon.Event,
    /// From any thread.
    halt: *const fn (ctx: *anyopaque) void,
    read: *const fn (ctx: *anyopaque, process: Handle, vaddr: u64, dst: []u8) u64,
    write: *const fn (ctx: *anyopaque, process: Handle, vaddr: u64, src: []const u8) bool,
    nextReadable: *const fn (ctx: *anyopaque, process: Handle, vaddr: u64) ?demon.Range,
    readRegs: *const fn (ctx: *anyopaque, thread: Handle, dst: *RegBlock) Allocator.Error!bool,
    writeRegs: *const fn (ctx: *anyopaque, thread: Handle, src: *const RegBlock) Allocator.Error!bool,
    moduleTlsVaddr: *const fn (ctx: *anyopaque, thread: Handle, module: Handle) ?u64,
    processes: *const fn (ctx: *anyopaque, arena: Allocator) Allocator.Error![]const demon.ProcessInfo,
};

/// Why a connection ended.
pub const End = enum {
    /// The debugger closed it, or it broke.
    closed,
    /// The debugger said nothing for too long.
    silent,
    /// The debugger sent what is no message.
    bad_message,
    /// This end is out of memory or threads.
    failed,
};

/// How often a target still running is told to halt once nobody is there.
const halt_again_ms = 100;

gpa: Allocator,
io: Io,
target: Target,
link: Link = undefined,
/// Whether the debugger is gone; said before its end sees this one's.
gone: std.atomic.Value(bool) = .init(false),

/// Guards what follows.
mutex: Io.Mutex = .init,
came: Io.Condition = .init,
waiting: std.ArrayList(Link.Frame) = .empty,
over: bool = false,
ended: bool = false,
why: End = .closed,

pub fn init(gpa: Allocator, io: Io, target: Target) Server {
    return .{ .gpa = gpa, .io = io, .target = target };
}

/// Serves `stream`, which stays the caller's, until the connection ends and
/// the target has ended what it held.
pub fn serve(s: *Server, stream: Io.net.Stream, opts: Link.Options) End {
    s.link.start(s.io, stream, opts, .{ .ctx = s, .read = readAll }) catch return .failed;
    const control = std.Thread.spawn(.{}, controlOn, .{s}) catch {
        s.link.stop();
        return .failed;
    };
    {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        while (!s.over) s.came.waitUncancelable(s.io, &s.mutex);
        // it may be about to run what the halt before did not find
        while (!s.ended) {
            s.target.halt(s.target.ctx);
            s.came.waitTimeout(s.io, &s.mutex, .{ .duration = .{ .raw = .fromMilliseconds(halt_again_ms), .clock = .awake } }) catch {};
        }
    }
    control.join();
    s.link.stop();
    for (s.waiting.items) |f| s.gpa.free(f.body);
    s.waiting.deinit(s.gpa);
    return if (s.link.silent.load(.acquire)) .silent else s.why;
}

/// Ends the connection, from any thread, while `serve` is under way.
pub fn cut(s: *Server) void {
    s.link.cut();
}

/// Sends what a program wrote, from any thread; nothing once the connection
/// is over.
pub fn output(s: *Server, pid: u32, bytes: []const u8) void {
    var w: codec.Writer = .{ .gpa = s.gpa };
    defer w.deinit();
    w.int(u32, pid) catch return;
    w.raw(bytes) catch return;
    s.link.send(0, .output, w.list.items) catch {};
}

fn readAll(ctx: *anyopaque) void {
    const s: *Server = @ptrCast(@alignCast(ctx));
    const why = s.readOn();
    s.gone.store(true, .release);
    s.link.cut();
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    s.why = why;
    s.over = true;
    s.came.broadcast(s.io);
}

fn readOn(s: *Server) End {
    while (true) {
        const f = s.link.next(s.gpa) catch |err| return switch (err) {
            error.ConnectionLost => .closed,
            error.BadMessage => .bad_message,
            error.OutOfMemory => .failed,
        };
        if (f.kind == .halt) {
            s.gpa.free(f.body);
            s.target.halt(s.target.ctx);
            continue;
        }
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const taken = if (s.waiting.items.len < messages.max_waiting) s.waiting.append(s.gpa, f) else error.TooMany;
        taken catch |err| {
            s.gpa.free(f.body);
            return if (err == error.TooMany) .bad_message else .failed;
        };
        s.came.broadcast(s.io);
    }
}

fn takeNext(s: *Server) ?Link.Frame {
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    while (true) {
        if (s.over) return null;
        if (s.waiting.items.len != 0) return s.waiting.orderedRemove(0);
        s.came.waitUncancelable(s.io, &s.mutex);
    }
}

fn controlOn(s: *Server) void {
    s.target.begin(s.target.ctx, s);
    var state: std.heap.ArenaAllocator = .init(s.gpa);
    defer state.deinit();
    while (s.takeNext()) |f| {
        defer s.gpa.free(f.body);
        _ = state.reset(.{ .retain_with_limit = 1 << 20 });
        // the thread that reads sees to the rest
        s.answer(state.allocator(), f) catch s.link.cut();
    }
    s.target.end(s.target.ctx);
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    s.ended = true;
    s.came.broadcast(s.io);
}

const AnswerError = messages.Error || error{ConnectionLost};

fn answer(s: *Server, arena: Allocator, f: Link.Frame) AnswerError!void {
    var r: codec.Reader = .{ .bytes = f.body };
    var w: codec.Writer = .{ .gpa = arena };
    const t = &s.target;
    const good = switch (f.kind) {
        .launch => blk: {
            const params = try messages.getLaunch(&r, arena);
            try r.end();
            if (params.cmd_line.len == 0) return error.BadMessage;
            switch (try t.launch(t.ctx, arena, params)) {
                .pid => |pid| try w.int(u32, pid),
                .refused => |why| {
                    try w.raw(why);
                    break :blk false;
                },
            }
            break :blk true;
        },
        .attach => blk: {
            const pid = try r.int(u32);
            try r.end();
            const why = try t.attach(t.ctx, arena, pid) orelse break :blk true;
            try w.raw(why);
            break :blk false;
        },
        .kill => blk: {
            const h = try r.handle();
            const code = try r.int(u32);
            try r.end();
            break :blk t.kill(t.ctx, h, code);
        },
        .detach => blk: {
            const h = try r.handle();
            try r.end();
            break :blk try t.detach(t.ctx, h);
        },
        .run => blk: {
            const ctrls = try messages.getRunCtrls(&r, arena);
            try r.end();
            const events = try t.run(t.ctx, arena, ctrls);
            try messages.putEvents(&w, events);
            // it is asked for next
            var regs: messages.ThreadRegs = .{ .thread = if (events.len != 0) events[events.len - 1].thread else .zero, .block = .{} };
            const got = !regs.thread.isZero() and try t.readRegs(t.ctx, regs.thread, &regs.block);
            try messages.putThreadRegs(&w, if (got) &regs else null);
            break :blk true;
        },
        .read => blk: {
            const h = try r.handle();
            const vaddr = try r.int(u64);
            const len = try r.int(u32);
            try r.end();
            if (len > messages.max_memory) return error.BadMessage;
            const dst = try w.list.addManyAsSlice(arena, len);
            const got = t.read(t.ctx, h, vaddr, dst);
            w.list.shrinkRetainingCapacity(@intCast(@min(got, len)));
            break :blk true;
        },
        .write => blk: {
            const h = try r.handle();
            const vaddr = try r.int(u64);
            if (r.left() > messages.max_memory) return error.BadMessage;
            break :blk t.write(t.ctx, h, vaddr, try r.raw(r.left()));
        },
        .next_readable => blk: {
            const h = try r.handle();
            const vaddr = try r.int(u64);
            try r.end();
            const range = t.nextReadable(t.ctx, h, vaddr) orelse break :blk false;
            try w.int(u64, range.min);
            try w.int(u64, range.max);
            break :blk true;
        },
        .read_regs => blk: {
            const h = try r.handle();
            try r.end();
            var block: RegBlock = .{};
            if (!try t.readRegs(t.ctx, h, &block)) break :blk false;
            try messages.putRegs(&w, &block);
            break :blk true;
        },
        .write_regs => blk: {
            const h = try r.handle();
            var block: RegBlock = .{};
            try messages.getRegs(&r, &block);
            try r.end();
            break :blk try t.writeRegs(t.ctx, h, &block);
        },
        .module_tls_vaddr => blk: {
            const thread = try r.handle();
            const module = try r.handle();
            try r.end();
            try w.int(u64, t.moduleTlsVaddr(t.ctx, thread, module) orelse break :blk false);
            break :blk true;
        },
        .processes => blk: {
            try r.end();
            try messages.putProcesses(&w, try t.processes(t.ctx, arena));
            break :blk true;
        },
        .here, .halt, .answer, .refused, .output => return error.BadMessage,
    };
    try s.link.send(f.id, if (good) .answer else .refused, w.list.items);
}
