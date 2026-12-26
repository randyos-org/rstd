//! A stub that waits for debuggers: it listens on 127.0.0.1, which nothing
//! changes, lets in one at a time that proves the secret, and ends after too
//! many that prove a wrong one. What happens is told to `Watcher`.

const std = @import("std");

const handshake = @import("handshake.zig");
const socket = @import("socket.zig");
const limited = @import("limited.zig").limited;
const Link = @import("Link.zig");
const Server = @import("Server.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;
const Host = @This();

pub const Options = struct {
    link: Link.Options = .{},
    /// For the proof to come.
    proof_ms: u32 = 10_000,
    /// The wrong proofs after which it ends.
    max_wrong: u32 = 10,
};

pub const Said = union(enum) {
    connected: handshake.About,
    /// The debugger is gone, and the target has ended what it held.
    disconnected: Server.End,
    /// One that did not prove the secret, the so manyeth.
    wrong_secret: u32,
    /// One of another protocol, whose it says.
    other_protocol: handshake.About,
    /// One that did not get as far.
    stranger,
    /// A second one, told that there is one.
    second,
};

/// Called on `run`'s thread, but `disconnected` on another.
pub const Watcher = struct {
    ctx: *anyopaque,
    said: *const fn (ctx: *anyopaque, said: Said) void,
};

pub const End = enum { stopped, too_many_wrong, failed };

gpa: Allocator,
io: Io,
secret: handshake.Secret,
version: []const u8,
target: Server.Target,
watcher: Watcher,
opts: Options,
listener: net.Server,

stopping: std.atomic.Value(bool) = .init(false),
/// Guards what follows.
mutex: Io.Mutex = .init,
/// The debugger let in, while its connection lasts.
session: ?*Session = null,

const Session = struct {
    server: Server,
    stream: net.Stream,
    thread: std.Thread = undefined,
    over: std.atomic.Value(bool) = .init(false),
};

/// Listens on 127.0.0.1, on `wanted_port` or, where that is 0, one the system
/// chooses.
pub fn init(gpa: Allocator, io: Io, wanted_port: u16, secret: handshake.Secret, version: []const u8, target: Server.Target, watcher: Watcher, opts: Options) net.IpAddress.ListenError!Host {
    const address: net.IpAddress = .{ .ip4 = .loopback(wanted_port) };
    return .{
        .gpa = gpa,
        .io = io,
        .secret = secret,
        .version = version,
        .target = target,
        .watcher = watcher,
        .opts = opts,
        .listener = try address.listen(io, .{}),
    };
}

pub fn deinit(h: *Host) void {
    h.listener.deinit(h.io);
}

pub fn port(h: *const Host) u16 {
    return h.listener.socket.address.getPort();
}

/// Lets debuggers in until `stop`, or too many wrong secrets; the last one's
/// connection has ended when it returns.
pub fn run(h: *Host) End {
    defer {
        h.cutSession();
        h.endSession(.wait);
    }
    var wrong: u32 = 0;
    while (true) {
        const stream = h.listener.accept(h.io) catch |err| {
            if (h.stopping.load(.acquire)) return .stopped;
            if (err == error.ConnectionAborted) continue;
            return .failed;
        };
        if (h.stopping.load(.acquire)) {
            stream.close(h.io);
            return .stopped;
        }
        h.endSession(.if_gone);
        var said = limited(h.io, h.opts.proof_ms, shakeHands, .{ h, stream }) catch .stranger;
        const let_in = said == .connected;
        if (!let_in) stream.close(h.io);
        if (said == .wrong_secret) {
            wrong += 1;
            said = .{ .wrong_secret = wrong };
        }
        h.watcher.said(h.watcher.ctx, said);
        if (wrong >= h.opts.max_wrong) return .too_many_wrong;
        if (let_in) h.begin(stream) catch {
            stream.close(h.io);
            return .failed;
        };
    }
}

/// Has `run` return, from any thread. The debugger's connection ends, and
/// with it what the target holds.
pub fn stop(h: *Host) void {
    h.stopping.store(true, .release);
    h.cutSession();
    // wakes the wait for the next one
    const stream = h.listener.socket.address.connect(h.io, .{ .mode = .stream }) catch return;
    stream.close(h.io);
}

fn cutSession(h: *Host) void {
    h.mutex.lockUncancelable(h.io);
    defer h.mutex.unlock(h.io);
    if (h.session) |s| s.stream.shutdown(h.io, .both) catch {};
}

/// What came of it; `.connected` where the debugger is let in.
fn shakeHands(h: *Host, stream: net.Stream) Said {
    const second = h.session != null;
    var nonce: [handshake.nonce_size]u8 = undefined;
    h.io.randomSecure(&nonce) catch return .stranger;
    const hello = handshake.makeHello(.{
        .about = .init(h.version),
        .state = if (second) .busy else .ready,
        .system = .windows,
        .machine = .x64,
    }, &nonce);

    // the proof's bytes and no more are read
    var in: socket.Reader = .init(stream, h.io, &.{});
    var out: socket.Writer = .init(stream, h.io, &.{});
    out.interface.writeAll(&hello) catch return .stranger;
    out.interface.flush() catch return .stranger;
    if (second) return .second;
    var proof: [handshake.proof_size]u8 = undefined;
    in.interface.readSliceAll(&proof) catch return .stranger;
    const judged = handshake.judge(&h.secret, &hello, &proof);
    if (judged.verdict == .stranger) return .stranger;
    const welcome = handshake.makeWelcome(judged.verdict, &h.secret, &hello, &proof);
    out.interface.writeAll(&welcome) catch return .stranger;
    out.interface.flush() catch return .stranger;
    return switch (judged.verdict) {
        .welcome => .{ .connected = judged.about },
        .wrong_secret => .{ .wrong_secret = 0 },
        .other_protocol => .{ .other_protocol = judged.about },
        .stranger => .stranger,
    };
}

fn begin(h: *Host, stream: net.Stream) (Allocator.Error || std.Thread.SpawnError)!void {
    const s = try h.gpa.create(Session);
    errdefer h.gpa.destroy(s);
    s.* = .{ .server = .init(h.gpa, h.io, h.target), .stream = stream };
    s.thread = try .spawn(.{}, serve, .{ h, s });
    h.mutex.lockUncancelable(h.io);
    defer h.mutex.unlock(h.io);
    h.session = s;
    // `stop` came before there was one to end
    if (h.stopping.load(.acquire)) stream.shutdown(h.io, .both) catch {};
}

fn serve(h: *Host, s: *Session) void {
    const why = s.server.serve(s.stream, h.opts.link);
    // the next one is let in as soon as this is said
    s.over.store(true, .release);
    h.watcher.said(h.watcher.ctx, .{ .disconnected = why });
}

/// Takes the session away once it is over, which is waited for, but where
/// its debugger is still there and `how` says so.
fn endSession(h: *Host, how: enum { wait, if_gone }) void {
    const s = h.session orelse return;
    if (how == .if_gone and !s.server.gone.load(.acquire) and !s.over.load(.acquire)) return;
    s.thread.join();
    h.mutex.lockUncancelable(h.io);
    defer h.mutex.unlock(h.io);
    h.session = null;
    s.stream.close(h.io);
    h.gpa.destroy(s);
}
