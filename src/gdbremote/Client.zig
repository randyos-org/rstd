//! The debugger's side of a connection: requests and their answers one at
//! a time, the target resumed and its stop waited for. A thread of its own
//! reads what comes, so that a wait has an end; the stream is the
//! caller's, who closes it before `deinit`. Any thread may ask; an answer
//! that does not come in time means the connection is lost, since one that
//! came late would be taken for the next one's.

const std = @import("std");
const packet = @import("packet.zig");
const stop = @import("stop.zig");
const target = @import("target.zig");
const x64 = @import("x64.zig");
const RegBlock = @import("../arch/x64/__root__.zig").RegBlock;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Client = @This();

pub const Error = Allocator.Error || error{
    /// The stream ended, broke the protocol, or gave no answer in time.
    ConnectionLost,
    /// The stub does not know the request.
    Unsupported,
    /// The stub answered with an error.
    Refused,
    /// The answer is not one to what was asked.
    BadAnswer,
    /// The target runs, and is not asked until it stops.
    Running,
};

pub const Options = struct { timeout_ms: u32 = 5000 };

/// What the stub said it does.
pub const Features = struct {
    /// The longest packet it takes.
    packet_size: usize = 400,
    multiprocess: bool = false,
    /// It describes its registers.
    describes: bool = false,
    /// `x`, memory in binary.
    binary_read: bool = false,
    no_ack: bool = false,
    /// `vCont` with a range to step through.
    range_step: bool = false,
};

pub const TrapKind = enum(u8) { software = '0', hardware = '1', write = '2', read = '3', access = '4' };

/// What a resumed thread does.
pub const Action = struct {
    do: Do,
    /// Every thread not named before, where null.
    thread: ?stop.ThreadId = null,

    pub const Do = union(enum) {
        go,
        /// With a signal given to it.
        go_with: u8,
        step,
        /// Steps until it leaves the range.
        step_range: struct { start: u64, end: u64 },
    };
};

gpa: Allocator,
io: Io,
in: *Io.Reader,
out: *Io.Writer,
opts: Options,
features: Features = .{},
description: target.Description = .{},
/// What `description` is kept in.
kept: std.heap.ArenaAllocator,
thread: std.Thread = undefined,

/// One request at a time.
asking: Io.Mutex = .init,
/// The bytes going out.
writing: Io.Mutex = .init,
/// Guards what the reading thread leaves.
mutex: Io.Mutex = .init,
came: Io.Condition = .init,
inbox: std.ArrayList([]u8) = .empty,
acks: u32 = 0,
naks: u32 = 0,
lost: bool = false,
no_ack: std.atomic.Value(bool) = .init(false),
running: std.atomic.Value(bool) = .init(false),
/// The thread that registers and memory are asked for; null where the
/// stub's own choice stands.
selected: ?stop.ThreadId = null,

/// Starts reading `in`. Both streams must outlive the client.
pub fn init(gpa: Allocator, io: Io, in: *Io.Reader, out: *Io.Writer, opts: Options) (Allocator.Error || std.Thread.SpawnError)!*Client {
    const c = try gpa.create(Client);
    errdefer gpa.destroy(c);
    c.* = .{ .gpa = gpa, .io = io, .in = in, .out = out, .opts = opts, .kept = .init(gpa) };
    c.thread = try .spawn(.{}, readAll, .{c});
    return c;
}

/// Ends the reading thread, for which `in` must have ended or fail.
pub fn deinit(c: *Client) void {
    c.thread.join();
    for (c.inbox.items) |p| c.gpa.free(p);
    c.inbox.deinit(c.gpa);
    c.kept.deinit();
    c.gpa.destroy(c);
}

pub fn isLost(c: *Client) bool {
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    return c.lost;
}

fn readAll(c: *Client) void {
    var reader: packet.Reader = .{};
    defer reader.deinit(c.gpa);
    while (true) {
        const item = reader.next(c.gpa, c.in) catch break;
        const quiet = c.no_ack.load(.acquire);
        switch (item) {
            .packet => if (!quiet) c.writeRaw("+") catch break,
            .bad => if (!quiet) c.writeRaw("-") catch break else break,
            else => {},
        }
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        switch (item) {
            .packet => |data| {
                const own = c.gpa.dupe(u8, data) catch break;
                c.inbox.append(c.gpa, own) catch {
                    c.gpa.free(own);
                    break;
                };
            },
            .ack => c.acks += 1,
            .nak => c.naks += 1,
            else => continue,
        }
        c.came.broadcast(c.io);
    }
    c.lose();
}

fn lose(c: *Client) void {
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    c.lost = true;
    c.came.broadcast(c.io);
}

fn writeRaw(c: *Client, bytes: []const u8) error{ConnectionLost}!void {
    c.writing.lockUncancelable(c.io);
    defer c.writing.unlock(c.io);
    c.out.writeAll(bytes) catch return error.ConnectionLost;
    c.out.flush() catch return error.ConnectionLost;
}

fn writePacket(c: *Client, data: []const u8) error{ConnectionLost}!void {
    c.writing.lockUncancelable(c.io);
    defer c.writing.unlock(c.io);
    packet.write(c.out, data) catch return error.ConnectionLost;
    c.out.flush() catch return error.ConnectionLost;
}

/// When a wait that begins now ends.
fn deadline(c: *Client, ms: u32) i96 {
    return Io.Timestamp.now(c.io, .awake).toNanoseconds() + @as(i96, ms) * std.time.ns_per_ms;
}

/// Waits, `mutex` held, for something to come; false at `end`.
fn waitLocked(c: *Client, end: i96) bool {
    const left = end - Io.Timestamp.now(c.io, .awake).toNanoseconds();
    if (left <= 0) return false;
    c.came.waitTimeout(c.io, &c.mutex, .{ .duration = .{ .raw = .fromNanoseconds(left), .clock = .awake } }) catch {};
    return true;
}

/// Sends one packet, again while the stub says it came badly.
fn send(c: *Client, data: []const u8) Error!void {
    for (0..5) |_| {
        {
            c.mutex.lockUncancelable(c.io);
            defer c.mutex.unlock(c.io);
            if (c.lost) return error.ConnectionLost;
            c.acks = 0;
            c.naks = 0;
        }
        c.writePacket(data) catch |err| {
            c.lose();
            return err;
        };
        if (c.no_ack.load(.acquire)) return;
        const end = c.deadline(c.opts.timeout_ms);
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        while (c.acks == 0 and c.naks == 0 and !c.lost) {
            if (!c.waitLocked(end)) c.lost = true;
        }
        if (c.lost) return error.ConnectionLost;
        if (c.acks != 0) return;
    }
    c.lose();
    return error.ConnectionLost;
}

/// The next packet that came, in `arena`; null where none did in time.
fn take(c: *Client, arena: Allocator, ms: u32) Error!?[]const u8 {
    const end = c.deadline(ms);
    c.mutex.lockUncancelable(c.io);
    defer c.mutex.unlock(c.io);
    while (c.inbox.items.len == 0) {
        if (c.lost) return error.ConnectionLost;
        if (!c.waitLocked(end)) return null;
    }
    const own = c.inbox.orderedRemove(0);
    defer c.gpa.free(own);
    return try arena.dupe(u8, own);
}

/// The answer to `data`, in `arena`: any but an empty one, which is
/// `Unsupported`, and an error, which is `Refused`.
pub fn request(c: *Client, arena: Allocator, data: []const u8) Error![]const u8 {
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    return c.ask(arena, data);
}

/// `request`, `asking` held.
fn ask(c: *Client, arena: Allocator, data: []const u8) Error![]const u8 {
    if (c.running.load(.acquire)) return error.Running;
    try c.send(data);
    const answer = try c.take(arena, c.opts.timeout_ms) orelse {
        c.lose();
        return error.ConnectionLost;
    };
    if (answer.len == 0) return error.Unsupported;
    // hexadecimal bytes are even in number, `E01` is not
    if (answer[0] == 'E' and (answer.len == 3 or std.mem.startsWith(u8, answer, "E."))) return error.Refused;
    return answer;
}

fn askOk(c: *Client, arena: Allocator, data: []const u8) Error!void {
    if (!std.mem.eql(u8, try c.ask(arena, data), "OK")) return error.BadAnswer;
}

/// Agrees with the stub on what both do, and reads the target's
/// description. Returns why the target stands still, in `arena`.
pub fn connect(c: *Client, arena: Allocator) !stop.Reply {
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    try c.negotiate(arena);
    if (c.features.describes) {
        const kept = c.kept.allocator();
        c.description = try target.read(kept, Documents{ .client = c });
    }
    const answer = try c.ask(arena, "?");
    return stop.parse(answer) orelse error.BadAnswer;
}

fn negotiate(c: *Client, arena: Allocator) Error!void {
    const said = c.ask(arena, "qSupported:multiprocess+;swbreak+;hwbreak+;vContSupported+") catch |err| switch (err) {
        error.Unsupported => "",
        else => return err,
    };
    var it = std.mem.splitScalar(u8, said, ';');
    var quiet = false;
    while (it.next()) |f| {
        if (std.mem.cutPrefix(u8, f, "PacketSize=")) |n| {
            c.features.packet_size = @intCast(std.math.clamp(packet.number(n) orelse continue, 64, 1 << 20));
        } else if (std.mem.eql(u8, f, "multiprocess+")) {
            c.features.multiprocess = true;
        } else if (std.mem.eql(u8, f, "qXfer:features:read+")) {
            c.features.describes = true;
        } else if (std.mem.eql(u8, f, "binary-upload+")) {
            c.features.binary_read = true;
        } else if (std.mem.eql(u8, f, "QStartNoAckMode+")) quiet = true;
    }
    if (quiet) {
        try c.askOk(arena, "QStartNoAckMode");
        c.no_ack.store(true, .release);
        c.features.no_ack = true;
    }
    const can = c.ask(arena, "vCont?") catch |err| switch (err) {
        error.Unsupported => "",
        else => return err,
    };
    var steps = false;
    var goes = false;
    var actions = std.mem.splitScalar(u8, std.mem.cutPrefix(u8, can, "vCont") orelse "", ';');
    while (actions.next()) |a| {
        if (std.mem.eql(u8, a, "s")) steps = true;
        if (std.mem.eql(u8, a, "c")) goes = true;
        if (std.mem.eql(u8, a, "r")) c.features.range_step = true;
    }
    if (!steps or !goes) return error.Unsupported;
}

/// Where the description's documents come from, `asking` held.
const Documents = struct {
    client: *Client,

    pub fn document(d: Documents, arena: Allocator, name: []const u8) Error![]const u8 {
        return d.client.transferLocked(arena, "features", name);
    }
};

/// The whole of an object of the stub's (`qXfer:OBJECT:read:ANNEX`).
pub fn transfer(c: *Client, arena: Allocator, object: []const u8, annex: []const u8) Error![]const u8 {
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    return c.transferLocked(arena, object, annex);
}

const max_transfer = 16 << 20;

fn transferLocked(c: *Client, arena: Allocator, object: []const u8, annex: []const u8) Error![]const u8 {
    var all: std.ArrayList(u8) = .empty;
    while (true) {
        const ask_for = try arena.print("qXfer:{s}:read:{s}:{x},{x}", .{ object, annex, all.items.len, c.features.packet_size - 4 });
        const got = try c.ask(arena, ask_for);
        try all.appendSlice(arena, got[1..]);
        switch (got[0]) {
            'l' => return all.items,
            'm' => if (got.len == 1 or all.items.len > max_transfer) return error.BadAnswer,
            else => return error.BadAnswer,
        }
    }
}

/// The target's threads, in `arena`.
pub fn threads(c: *Client, arena: Allocator) Error![]const stop.ThreadId {
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    var out: std.ArrayList(stop.ThreadId) = .empty;
    var got = try c.ask(arena, "qfThreadInfo");
    while (got[0] == 'm') {
        var it = std.mem.splitScalar(u8, got[1..], ',');
        while (it.next()) |t| try out.append(arena, stop.ThreadId.parse(t) orelse return error.BadAnswer);
        got = try c.ask(arena, "qsThreadInfo");
    }
    if (got[0] != 'l') return error.BadAnswer;
    return out.items;
}

/// What the stub says of a thread, for a person to read.
pub fn threadInfo(c: *Client, arena: Allocator, thread: stop.ThreadId) Error![]const u8 {
    const text = try c.request(arena, try arena.print("qThreadExtraInfo,{f}", .{thread}));
    const out = try arena.alloc(u8, text.len / 2);
    return packet.unhex(out, text) orelse error.BadAnswer;
}

/// The thread whose registers and memory are asked for next.
fn select(c: *Client, arena: Allocator, thread: stop.ThreadId) Error!void {
    if (c.selected) |s| if (s.eql(thread)) return;
    try c.askOk(arena, try arena.print("Hg{f}", .{thread}));
    c.selected = thread;
}

/// A thread's registers, those the stub cannot tell left out.
pub fn readRegs(c: *Client, thread: stop.ThreadId, block: *RegBlock) Error!void {
    var arena: std.heap.ArenaAllocator = .init(c.gpa);
    defer arena.deinit();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    try c.select(arena.allocator(), thread);
    const text = try c.ask(arena.allocator(), "g");
    block.* = .{};
    for (c.description.registers) |r| {
        const at = r.offset * 2;
        if (at + r.size() * 2 > text.len) break;
        c.takeRegister(r, text[at..][0 .. r.size() * 2], block);
    }
}

/// Puts one register's hexadecimal value in the block; an unknown one,
/// written `xx`, is left.
fn takeRegister(_: *const Client, r: target.Register, hex: []const u8, block: *RegBlock) void {
    var buf: [128]u8 = undefined;
    if (packet.unhex(&buf, hex)) |value| x64.put(block, r, value);
}

/// The registers a stop brought, put in the block over what it has; the
/// count of them.
pub fn takeRegs(c: *const Client, reply: stop.Reply, block: *RegBlock) usize {
    var it = reply.registers();
    var n: usize = 0;
    while (it.next()) |reg| {
        const r = c.description.byNumber(reg.number) orelse continue;
        c.takeRegister(r, reg.hex, block);
        n += 1;
    }
    return n;
}

/// Writes a thread's registers, those of the target that a block has no
/// place for as they were.
pub fn writeRegs(c: *Client, thread: stop.ThreadId, block: *const RegBlock) Error!void {
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    const arena = state.allocator();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    try c.select(arena, thread);
    const text = try c.ask(arena, "g");
    const old = try arena.alloc(u8, text.len / 2);
    // one the stub cannot tell would be written as something
    const all = packet.unhex(old, text) orelse return error.Refused;
    x64.write(all, c.description, block);
    try c.askOk(arena, try arena.print("G{x}", .{all}));
}

const page = 0x1000;

/// Memory from `addr` on, as `thread` sees it where one is given: the
/// count of bytes read, up to the first page that does not.
pub fn readMemory(c: *Client, thread: ?stop.ThreadId, addr: u64, dst: []u8) Error!usize {
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    const arena = state.allocator();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    if (thread) |t| try c.select(arena, t);
    const most = (c.features.packet_size - 1) / 2;
    var done: usize = 0;
    var by_page = false;
    while (done < dst.len) {
        const at = addr +% done;
        var n = @min(dst.len - done, most);
        const to_page: usize = @intCast(page - at % page);
        if (by_page) n = @min(n, to_page);
        const got = c.readPart(arena, at, dst[done..][0..n]) catch |err| switch (err) {
            // one page of several may be what does not read
            error.Refused => if (!by_page and n > to_page) {
                by_page = true;
                continue;
            } else break,
            else => return err,
        };
        done += got;
        if (got == 0) break;
        _ = state.reset(.retain_capacity);
    }
    return done;
}

fn readPart(c: *Client, arena: Allocator, addr: u64, dst: []u8) Error!usize {
    if (c.features.binary_read) {
        const got = try c.ask(arena, try arena.print("x{x},{x}", .{ addr, dst.len }));
        if (got[0] != 'b' or got.len - 1 > dst.len) return error.BadAnswer;
        @memcpy(dst[0 .. got.len - 1], got[1..]);
        return got.len - 1;
    }
    const got = try c.ask(arena, try arena.print("m{x},{x}", .{ addr, dst.len }));
    return (packet.unhex(dst, got) orelse return error.BadAnswer).len;
}

pub fn writeMemory(c: *Client, thread: ?stop.ThreadId, addr: u64, src: []const u8) Error!void {
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    const arena = state.allocator();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    if (thread) |t| try c.select(arena, t);
    const most = (c.features.packet_size - 40) / 2;
    var done: usize = 0;
    while (done < src.len) {
        const part = src[done..][0..@min(src.len - done, most)];
        try c.askOk(arena, try arena.print("M{x},{x}:{x}", .{ addr +% done, part.len, part }));
        done += part.len;
        _ = state.reset(.retain_capacity);
    }
}

/// Puts a trap in or takes it out. `size` is the bytes watched, or what
/// the architecture calls a breakpoint's kind (1 on x64).
pub fn trap(c: *Client, kind: TrapKind, in: bool, addr: u64, size: u64) Error!void {
    var buf: [64]u8 = undefined;
    const data = std.fmt.bufPrint(&buf, "{c}{c},{x},{x}", .{ @as(u8, if (in) 'Z' else 'z'), @backingInt(kind), addr, size }) catch unreachable;
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    try c.askOk(state.allocator(), data);
}

/// Lets the threads go; `waitStop` gives what comes of it. A thread no
/// action is for stays where it is.
pub fn resumeWith(c: *Client, actions: []const Action) Error!void {
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    var text: Io.Writer.Allocating = .init(state.allocator());
    writeActions(&text.writer, actions) catch return error.OutOfMemory;
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    if (c.running.load(.acquire)) return error.Running;
    // a stop is for the stub's own choice of thread again
    c.selected = null;
    try c.send(text.written());
    c.running.store(true, .release);
}

fn writeActions(w: *Io.Writer, actions: []const Action) Io.Writer.Error!void {
    try w.writeAll("vCont");
    for (actions) |a| {
        switch (a.do) {
            .go => try w.writeAll(";c"),
            .go_with => |s| try w.print(";C{x:0>2}", .{s}),
            .step => try w.writeAll(";s"),
            .step_range => |r| try w.print(";r{x},{x}", .{ r.start, r.end }),
        }
        if (a.thread) |t| try w.print(":{f}", .{t});
    }
}

/// What the resumed target says next, in `arena`: that it stopped, or
/// `output`, after which it runs on. Null after `ms` with nothing said.
pub fn waitStop(c: *Client, arena: Allocator, ms: u32) Error!?stop.Reply {
    if (!c.running.load(.acquire)) return error.BadAnswer;
    const data = try c.take(arena, ms) orelse return null;
    if (data.len != 0 and data[0] == 'E') {
        c.running.store(false, .release);
        return error.Refused;
    }
    const reply = stop.parse(data) orelse return error.BadAnswer;
    if (reply != .output) c.running.store(false, .release);
    return reply;
}

/// Asks a running target to stop, from any thread; the stop comes to
/// `waitStop`.
pub fn interrupt(c: *Client) error{ConnectionLost}!void {
    try c.writeRaw(&.{packet.interrupt});
}

/// Lets the target go on without a debugger.
pub fn detach(c: *Client, pid: ?u64) Error!void {
    var buf: [32]u8 = undefined;
    const data = if (pid) |p| std.fmt.bufPrint(&buf, "D;{x}", .{p}) catch unreachable else "D";
    var state: std.heap.ArenaAllocator = .init(c.gpa);
    defer state.deinit();
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    try c.askOk(state.allocator(), data);
}

/// Ends the target; no answer is waited for, since a stub may end too.
pub fn kill(c: *Client) Error!void {
    c.asking.lockUncancelable(c.io);
    defer c.asking.unlock(c.io);
    if (c.running.load(.acquire)) return error.Running;
    try c.writePacket("k");
}
