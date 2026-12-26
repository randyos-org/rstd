//! The debugger's end: a stub's processes, asked for as `rstd.demon.Demon`'s
//! are. One thread runs, launches, attaches, kills and detaches; others may
//! read and write memory and registers meanwhile, each waiting for its own
//! answer, but not while a run is under way, which the caller sees to, as
//! nothing else is answered then. An answer that does not come in time cuts
//! the connection, and from then on all fails with `error.ConnectionLost`.

const std = @import("std");
const codec = @import("codec.zig");
const demon = @import("../__root__.zig");
const handshake = @import("handshake.zig");
const messages = @import("messages.zig");
const socket = @import("socket.zig");
const limited = @import("limited.zig").limited;
const Link = @import("Link.zig");
const RegBlock = @import("../../arch/x64/__root__.zig").RegBlock;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;
const Handle = demon.Handle;
const Kind = messages.Kind;
const Client = @This();

pub const Error = Allocator.Error || error{ConnectionLost};

pub const OpenError = Allocator.Error || Link.StartError || net.IpAddress.ConnectError || Io.RandomSecureError || error{
    /// The other end is no stub, or closed the connection.
    NoStub,
    /// It said nothing for too long.
    NoAnswer,
    /// `about` says which protocol it has.
    OtherProtocol,
    /// It is not of an x64 Windows machine.
    OtherMachine,
    /// Another debugger is connected to it.
    Busy,
    WrongSecret,
    /// It let this end in without knowing the secret itself.
    Impostor,
};

/// Called on the thread that reads.
pub const Sink = struct {
    ctx: *anyopaque,
    /// What a program wrote.
    output: *const fn (ctx: *anyopaque, pid: u32, bytes: []const u8) void,
    /// The connection is lost, but for `close`.
    lost: ?*const fn (ctx: *anyopaque) void = null,
};

pub const Options = struct {
    link: Link.Options = .{},
    /// For the handshake.
    open_ms: u32 = 10_000,
    /// For an answer, but a run's.
    answer_ms: u32 = 10_000,
    /// For a program to start, which a virus scanner may look at first.
    launch_ms: u32 = 60_000,
};

/// A request whose answer has not come; the asking thread's.
const Slot = struct { id: u32, body: ?[]u8 = null, refused: bool = false };

gpa: Allocator,
io: Io,
opts: Options,
sink: Sink,
about: handshake.About,
link: Link = undefined,
closing: std.atomic.Value(bool) = .init(false),

/// Guards what follows.
mutex: Io.Mutex = .init,
came: Io.Condition = .init,
slots: std.ArrayList(*Slot) = .empty,
last_id: u32 = 0,
lost: bool = false,
/// The registers of the thread the last run stopped in, until the next.
kept: ?messages.ThreadRegs = null,

/// Connects to the stub at `address` and proves the secret. `about` says
/// what the stub said of itself, where it did.
pub fn open(gpa: Allocator, io: Io, address: net.IpAddress, secret: *const handshake.Secret, version: []const u8, sink: Sink, opts: Options, about: *handshake.About) OpenError!*Client {
    const stream = try address.connect(io, .{ .mode = .stream });
    errdefer stream.close(io);
    const proved = limited(io, opts.open_ms, prove, .{ io, stream, secret, version, about }) catch |err| switch (err) {
        error.TooLate => return error.NoAnswer,
        error.ConcurrencyUnavailable => return error.ConcurrencyUnavailable,
    };
    try proved;
    const c = try gpa.create(Client);
    errdefer gpa.destroy(c);
    c.* = .{ .gpa = gpa, .io = io, .opts = opts, .sink = sink, .about = about.* };
    try c.link.start(io, stream, opts.link, .{ .ctx = c, .read = readAll });
    return c;
}

/// Closes the connection, at which the stub ends what it started and lets
/// go what it attached to. Nobody waits for an answer any more.
pub fn close(c: *Client) void {
    c.closing.store(true, .release);
    c.link.stop();
    c.link.stream.close(c.io);
    c.slots.deinit(c.gpa);
    c.gpa.destroy(c);
}

fn prove(io: Io, stream: net.Stream, secret: *const handshake.Secret, version: []const u8, about: *handshake.About) OpenError!void {
    // exactly what is asked for is read, as the link reads what follows
    var in: socket.Reader = .init(stream, io, &.{});
    var out: socket.Writer = .init(stream, io, &.{});
    var hello: [handshake.hello_size]u8 = undefined;
    in.interface.readSliceAll(&hello) catch return error.NoStub;
    const said = handshake.readHello(&hello) orelse return error.NoStub;
    about.* = said.about;
    var nonce: [handshake.nonce_size]u8 = undefined;
    try io.randomSecure(&nonce);
    const same = said.about.protocol == handshake.protocol;
    if (same and said.state == .busy) return error.Busy;
    if (same and (said.system != .windows or said.machine != .x64)) return error.OtherMachine;
    // to one of another protocol this end says only what it is
    const proof = handshake.makeProof(if (same) secret else null, .init(version), &hello, &nonce);
    out.interface.writeAll(&proof) catch return if (same) error.NoStub else error.OtherProtocol;
    out.interface.flush() catch return if (same) error.NoStub else error.OtherProtocol;
    if (!same) return error.OtherProtocol;
    var welcome: [handshake.welcome_size]u8 = undefined;
    in.interface.readSliceAll(&welcome) catch return error.NoStub;
    return switch (handshake.readWelcome(secret, &hello, &proof, &welcome)) {
        .welcome => {},
        .wrong_secret => error.WrongSecret,
        .other_protocol => error.OtherProtocol,
        .stranger => error.Impostor,
    };
}

fn readAll(ctx: *anyopaque) void {
    const c: *Client = @ptrCast(@alignCast(ctx));
    while (true) {
        const f = c.link.next(c.gpa) catch break;
        const took = c.take(f);
        if (!took) c.gpa.free(f.body);
        if (!took and f.kind != .output) break;
    }
    c.link.cut();
    {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        c.lost = true;
        c.came.broadcast(c.io);
    }
    if (c.closing.load(.acquire)) return;
    if (c.sink.lost) |f| f(c.sink.ctx);
}

/// Whether the frame's body went to who waits for it; output's never does.
fn take(c: *Client, f: Link.Frame) bool {
    switch (f.kind) {
        .output => {
            if (f.body.len > 4) c.sink.output(c.sink.ctx, std.mem.readInt(u32, f.body[0..4], .little), f.body[4..]);
            return false;
        },
        .answer, .refused => {
            c.mutex.lockUncancelable(c.io);
            defer c.mutex.unlock(c.io);
            for (c.slots.items, 0..) |s, i| {
                if (s.id != f.id) continue;
                s.body = f.body;
                s.refused = f.kind == .refused;
                _ = c.slots.swapRemove(i);
                c.came.broadcast(c.io);
                return true;
            }
            return false;
        },
        else => return false,
    }
}

const Answer = struct { body: []u8, refused: bool };

/// Asks and waits for the answer, for as long as the connection holds where
/// `limit_ms` is null. Its body is `gpa`'s.
fn ask(c: *Client, kind: Kind, body: []const u8, limit_ms: ?u32) Error!Answer {
    var slot: Slot = .{ .id = 0 };
    {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        if (c.lost) return error.ConnectionLost;
        c.last_id +%= 1;
        slot.id = c.last_id;
        try c.slots.append(c.gpa, &slot);
    }
    const sent = c.link.send(slot.id, kind, body);
    const end = Io.Timestamp.now(c.io, .awake).toNanoseconds() + @as(i96, limit_ms orelse 0) * std.time.ns_per_ms;
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    while (true) {
        if (slot.body) |b| return .{ .body = b, .refused = slot.refused };
        const left = end - Io.Timestamp.now(c.io, .awake).toNanoseconds();
        if (c.lost or std.meta.isError(sent) or (limit_ms != null and left <= 0)) {
            for (c.slots.items, 0..) |s, i| if (s == &slot) {
                _ = c.slots.swapRemove(i);
                break;
            };
            c.lost = true;
            c.link.cut();
            return error.ConnectionLost;
        }
        if (limit_ms == null) c.came.waitUncancelable(c.io, &c.mutex) else c.came.waitTimeout(c.io, &c.mutex, .{ .duration = .{ .raw = .fromNanoseconds(left), .clock = .awake } }) catch {};
    }
}

/// The stub broke the protocol.
fn broken(c: *Client, err: messages.Error) Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    c.link.cut();
    return error.ConnectionLost;
}

/// Ends the connection for what came over it; it stays to be closed.
pub fn cut(c: *Client) void {
    c.link.cut();
}

pub fn isLost(c: *Client) bool {
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    return c.lost;
}

fn writer(c: *Client) codec.Writer {
    return .{ .gpa = c.gpa };
}

pub const Launched = union(enum) { pid: u32, refused: []const u8 };

/// Starts a program there; its process ID, or in `arena` why it did not
/// start.
pub fn launch(c: *Client, arena: Allocator, params: messages.Launch) Error!Launched {
    var w = c.writer();
    defer w.deinit();
    try messages.putLaunch(&w, params);
    const a = try c.ask(.launch, w.list.items, c.opts.launch_ms);
    defer c.gpa.free(a.body);
    if (a.refused) return .{ .refused = try printable(arena, a.body) };
    var r: codec.Reader = .{ .bytes = a.body };
    return .{ .pid = r.int(u32) catch |err| return c.broken(err) };
}

/// The other end's words, with nothing that is no text in them.
fn printable(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const out = try arena.dupe(u8, s[0..@min(s.len, 1024)]);
    for (out) |*b| if (b.* < ' ') {
        b.* = ' ';
    };
    return if (std.unicode.utf8ValidateSlice(out)) out else "";
}

/// Attaches to a process there; null, or in `arena` why not.
pub fn attach(c: *Client, arena: Allocator, pid: u32) Error!?[]const u8 {
    var body: [4]u8 = undefined;
    std.mem.writeInt(u32, &body, pid, .little);
    const a = try c.ask(.attach, &body, c.opts.launch_ms);
    defer c.gpa.free(a.body);
    return if (a.refused) try printable(arena, a.body) else null;
}

/// Asks what is answered with yes or no.
fn yes(c: *Client, kind: Kind, body: []const u8) Error!bool {
    const a = try c.ask(kind, body, c.opts.answer_ms);
    defer c.gpa.free(a.body);
    return !a.refused;
}

pub fn kill(c: *Client, process: Handle, exit_code: u32) Error!bool {
    var w = c.writer();
    defer w.deinit();
    try w.handle(process);
    try w.int(u32, exit_code);
    return c.yes(.kill, w.list.items);
}

pub fn detach(c: *Client, process: Handle) Error!bool {
    var w = c.writer();
    defer w.deinit();
    try w.handle(process);
    return c.yes(.detach, w.list.items);
}

/// `Demon.run` there; the events, in `arena`.
pub fn run(c: *Client, arena: Allocator, ctrls: demon.RunCtrls) Error![]demon.Event {
    c.keep(null);
    var w = c.writer();
    defer w.deinit();
    try messages.putRunCtrls(&w, ctrls);
    const a = try c.ask(.run, w.list.items, null);
    defer c.gpa.free(a.body);
    if (a.refused) return &.{};
    const body = try arena.dupe(u8, a.body);
    var r: codec.Reader = .{ .bytes = body };
    const events = messages.getEvents(&r, arena) catch |err| return c.broken(err);
    const regs = messages.getThreadRegs(&r) catch |err| return c.broken(err);
    r.end() catch |err| return c.broken(err);
    c.keep(regs);
    return events;
}

fn keep(c: *Client, regs: ?messages.ThreadRegs) void {
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    c.kept = regs;
}

/// Asks what runs there to stop, from any thread; whether that was sent.
pub fn halt(c: *Client) bool {
    c.link.send(0, .halt, "") catch return false;
    return true;
}

/// `Demon.read` there, in parts.
pub fn read(c: *Client, process: Handle, vaddr: u64, dst: []u8) Error!u64 {
    var done: usize = 0;
    while (done < dst.len) {
        const part = dst[done..][0..@min(dst.len - done, messages.max_memory)];
        var w = c.writer();
        defer w.deinit();
        try w.handle(process);
        try w.int(u64, vaddr +% done);
        try w.int(u32, @intCast(part.len));
        const a = try c.ask(.read, w.list.items, c.opts.answer_ms);
        defer c.gpa.free(a.body);
        if (a.refused) break;
        if (a.body.len > part.len) return c.broken(error.BadMessage);
        @memcpy(part[0..a.body.len], a.body);
        done += a.body.len;
        if (a.body.len < part.len) break;
    }
    return done;
}

/// `Demon.write` there; whether all of `src` was written.
pub fn write(c: *Client, process: Handle, vaddr: u64, src: []const u8) Error!bool {
    var done: usize = 0;
    while (done < src.len) {
        const part = src[done..][0..@min(src.len - done, messages.max_memory)];
        var w = c.writer();
        defer w.deinit();
        try w.handle(process);
        try w.int(u64, vaddr +% done);
        try w.raw(part);
        if (!try c.yes(.write, w.list.items)) return false;
        done += part.len;
    }
    return true;
}

pub fn nextReadable(c: *Client, process: Handle, vaddr: u64) Error!?demon.Range {
    var w = c.writer();
    defer w.deinit();
    try w.handle(process);
    try w.int(u64, vaddr);
    const a = try c.ask(.next_readable, w.list.items, c.opts.answer_ms);
    defer c.gpa.free(a.body);
    if (a.refused) return null;
    var r: codec.Reader = .{ .bytes = a.body };
    const min = r.int(u64) catch |err| return c.broken(err);
    const max = r.int(u64) catch |err| return c.broken(err);
    // one before `vaddr` would have a search go round for ever
    if (min < vaddr or max <= min) return c.broken(error.BadMessage);
    return .{ .min = min, .max = max };
}

pub fn readRegs(c: *Client, thread: Handle, dst: *RegBlock) Error!bool {
    {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        if (c.kept) |*k| if (k.thread.eql(thread)) {
            dst.* = k.block;
            return true;
        };
    }
    var w = c.writer();
    defer w.deinit();
    try w.handle(thread);
    const a = try c.ask(.read_regs, w.list.items, c.opts.answer_ms);
    defer c.gpa.free(a.body);
    if (a.refused) return false;
    var r: codec.Reader = .{ .bytes = a.body };
    messages.getRegs(&r, dst) catch |err| return c.broken(err);
    return true;
}

pub fn writeRegs(c: *Client, thread: Handle, src: *const RegBlock) Error!bool {
    c.keep(null);
    var w = c.writer();
    defer w.deinit();
    try w.handle(thread);
    try messages.putRegs(&w, src);
    return c.yes(.write_regs, w.list.items);
}

pub fn moduleTlsVaddr(c: *Client, thread: Handle, module: Handle) Error!?u64 {
    var w = c.writer();
    defer w.deinit();
    try w.handle(thread);
    try w.handle(module);
    const a = try c.ask(.module_tls_vaddr, w.list.items, c.opts.answer_ms);
    defer c.gpa.free(a.body);
    if (a.refused) return null;
    var r: codec.Reader = .{ .bytes = a.body };
    return r.int(u64) catch |err| return c.broken(err);
}

/// The processes that run there, in `arena`.
pub fn processes(c: *Client, arena: Allocator) Error![]demon.ProcessInfo {
    const a = try c.ask(.processes, "", c.opts.answer_ms);
    defer c.gpa.free(a.body);
    if (a.refused) return &.{};
    var r: codec.Reader = .{ .bytes = try arena.dupe(u8, a.body) };
    const list = messages.getProcesses(&r, arena) catch |err| return c.broken(err);
    r.end() catch |err| return c.broken(err);
    return list;
}
