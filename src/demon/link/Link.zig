//! A connection as both ends have it after the handshake: frames written by
//! any thread and read by a task, and a thread of its own that says now and
//! then that this end is there and cuts the connection once the other has
//! been silent for too long. Whatever breaks a rule cuts it too.

const std = @import("std");
const abort = @import("abort.zig").abort;
const limited = @import("limited.zig").limited;
const messages = @import("messages.zig");
const socket = @import("socket.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;
const Kind = messages.Kind;
const Link = @This();

pub const Options = struct {
    /// How often this end says that it is there.
    beat_ms: u32 = 2_000,
    /// How long the other may say nothing.
    silence_ms: u32 = 10_000,
};

pub const Frame = struct { kind: Kind, id: u32, body: []u8 };

pub const Error = Allocator.Error || error{
    /// The other end closed it, was silent for too long, or this end cut it.
    ConnectionLost,
    BadMessage,
};

/// Called once, to read all there is with `next`.
pub const Reader = struct { ctx: *anyopaque, read: *const fn (ctx: *anyopaque) void };

pub const StartError = std.Thread.SpawnError || Io.ConcurrentError;

const header_size = 9;
/// How long the other end has to close a connection that is cut, before what
/// still waits for it is ended.
const grace_ms = 500;

io: Io,
stream: net.Stream,
opts: Options,
in_buf: [16 << 10]u8 = undefined,
out_buf: [16 << 10]u8 = undefined,
in: socket.Reader = undefined,
out: socket.Writer = undefined,
writing: Io.Mutex = .init,
/// When it began, in milliseconds; `heard` counts from it.
began_ms: i64 = 0,
/// When something last came, in milliseconds after `began_ms`, wrapping
/// in 49 days: only its distance from now is read, which a cut keeps
/// near `silence_ms`. 32 bits, as 32-bit targets have no 64-bit atomics.
heard: std.atomic.Value(u32) = .init(0),
silent: std.atomic.Value(bool) = .init(false),
beat: std.Thread = undefined,
/// What reads, whose end is the connection's.
reader: Reader,
task: Io.Future(void) = undefined,
read_done: Io.Event = .unset,
cut_now: Io.Event = .unset,
is_cut: std.atomic.Value(bool) = .init(false),

/// Begins on `stream`, which stays the caller's to close, in `l`'s final
/// place.
pub fn start(l: *Link, io: Io, stream: net.Stream, opts: Options, reader: Reader) StartError!void {
    l.* = .{ .io = io, .stream = stream, .opts = opts, .reader = reader };
    l.began_ms = l.nowMs();
    l.in = .init(stream, io, &l.in_buf);
    l.out = .init(stream, io, &l.out_buf);
    l.hear();
    l.task = try io.concurrent(readOn, .{l});
    errdefer {
        abort(io, stream);
        l.task.cancel(io);
    }
    l.beat = try .spawn(.{}, beatOn, .{l});
}

/// Cuts the connection and waits until nothing reads any more, nor waits to
/// write.
pub fn stop(l: *Link) void {
    l.cut();
    l.beat.join();
}

fn readOn(l: *Link) void {
    defer l.read_done.set(l.io);
    l.reader.read(l.reader.ctx);
    l.cut();
}

/// Ends the connection, from any thread: what waits for it gets
/// `error.ConnectionLost`.
pub fn cut(l: *Link) void {
    if (l.is_cut.swap(true, .acq_rel)) return;
    l.stream.shutdown(l.io, .both) catch {};
    l.cut_now.set(l.io);
}

fn waitMs(l: *Link, event: *Io.Event, ms: u32) void {
    event.waitTimeout(l.io, .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } }) catch {};
}

fn nowMs(l: *Link) i64 {
    return Io.Timestamp.now(l.io, .awake).toMilliseconds();
}

/// Milliseconds since it began, wrapping.
fn sinceMs(l: *Link) u32 {
    return @truncate(@as(u64, @intCast(@max(l.nowMs() - l.began_ms, 0))));
}

fn hear(l: *Link) void {
    l.heard.store(l.sinceMs(), .release);
}

fn beatOn(l: *Link) void {
    while (true) {
        l.waitMs(&l.cut_now, l.opts.beat_ms);
        if (l.cut_now.isSet()) break;
        // read before the clock, so that it is never after it
        const heard = l.heard.load(.acquire);
        if (l.sinceMs() -% heard > l.opts.silence_ms) {
            l.silent.store(true, .release);
            l.cut();
            break;
        }
        // one being sent says it as well
        if (!l.writing.tryLock()) continue;
        defer l.writing.unlock(l.io);
        // it may wait for one that no longer reads
        const said = limited(l.io, l.opts.silence_ms, write, .{ l, 0, .here, "" }) catch error.WriteFailed;
        said catch l.cut();
    }
    l.waitMs(&l.read_done, grace_ms);
    l.task.cancel(l.io);
    // a write may still wait
    if (l.writing.tryLock()) l.writing.unlock(l.io) else abort(l.io, l.stream);
}

fn write(l: *Link, id: u32, kind: Kind, body: []const u8) Io.Writer.Error!void {
    const w = &l.out.interface;
    var header: [header_size]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], @intCast(body.len), .little);
    std.mem.writeInt(u32, header[4..8], id, .little);
    header[8] = @backingInt(kind);
    try w.writeAll(&header);
    try w.writeAll(body);
    try w.flush();
}

/// Sends a frame, from any thread. A body too long for one cuts the
/// connection.
pub fn send(l: *Link, id: u32, kind: Kind, body: []const u8) error{ConnectionLost}!void {
    l.writing.lockUncancelable(l.io);
    defer l.writing.unlock(l.io);
    if (body.len <= messages.max_body and !l.is_cut.load(.acquire)) if (l.write(id, kind, body)) |_| return else |_| {};
    l.cut();
    return error.ConnectionLost;
}

/// The next frame that says something, its body `gpa`'s, for one thread.
pub fn next(l: *Link, gpa: Allocator) Error!Frame {
    const r = &l.in.interface;
    while (true) {
        var header: [header_size]u8 = undefined;
        r.readSliceAll(&header) catch return error.ConnectionLost;
        l.hear();
        const len = std.mem.readInt(u32, header[0..4], .little);
        const kind = std.enums.fromInt(Kind, header[8]) orelse return error.BadMessage;
        if (len > messages.max_body or (kind == .here and len != 0)) return error.BadMessage;
        if (kind == .here) continue;
        const body = try gpa.alloc(u8, len);
        errdefer gpa.free(body);
        // a long one is heard as it comes
        var at: usize = 0;
        while (at < body.len) {
            const n = @min(body.len - at, 64 << 10);
            r.readSliceAll(body[at..][0..n]) catch return error.ConnectionLost;
            at += n;
            l.hear();
        }
        return .{ .kind = kind, .id = std.mem.readInt(u32, header[4..8], .little), .body = body };
    }
}
