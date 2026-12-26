//! A stub's side of a connection: the debugger's requests read and
//! answered for a target the caller gives as a table of functions, until
//! the debugger lets go, kills, or is gone. One thread, one debugger, one
//! process of one or more threads. It opens nothing by itself: the stream
//! is the caller's.

const std = @import("std");
const packet = @import("packet.zig");
const stop = @import("stop.zig");
const Client = @import("Client.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Server = @This();

/// Why the target stands still.
pub const Stop = struct {
    signal: stop.Signal = .trap,
    thread: u64 = 1,
    reason: stop.Reason = .none,
};

pub const Resumed = union(enum) {
    stopped: Stop,
    exited: u8,
    /// It runs on until the debugger interrupts it.
    runs,
};

/// What a resumed thread does.
pub const Action = struct { do: Client.Action.Do, thread: ?u64 };

pub const Target = struct {
    ctx: *anyopaque,
    /// The document `target.xml`.
    description: []const u8,
    threads: *const fn (ctx: *anyopaque) []const u64,
    /// The registers in the order of the description, and the bytes
    /// written; null for no such thread.
    readRegs: *const fn (ctx: *anyopaque, thread: u64, dst: []u8) ?usize,
    writeRegs: *const fn (ctx: *anyopaque, thread: u64, src: []const u8) bool,
    /// Whether all of `dst` could be read.
    readMemory: *const fn (ctx: *anyopaque, addr: u64, dst: []u8) bool,
    writeMemory: *const fn (ctx: *anyopaque, addr: u64, src: []const u8) bool,
    trap: *const fn (ctx: *anyopaque, kind: Client.TrapKind, in: bool, addr: u64, size: u64) bool,
    resumeWith: *const fn (ctx: *anyopaque, actions: []const Action) Resumed,
    interrupt: *const fn (ctx: *anyopaque) Stop,
};

pub const Options = struct {
    packet_size: usize = 4096,
    no_ack: bool = true,
    multiprocess: bool = false,
    binary_read: bool = false,
    /// Registers sent with a stop, by the number and the place in the
    /// description's order.
    stop_regs: []const StopReg = &.{},

    pub const StopReg = struct { number: u32, offset: u32, size: u32 };
};

/// How a session ended.
pub const End = enum { detached, killed, gone };

pub const Error = Allocator.Error || Io.Writer.Error || error{ProtocolBroken};

gpa: Allocator,
in: *Io.Reader,
out: *Io.Writer,
target: Target,
opts: Options = .{},
quiet: bool = false,
multiprocess: bool = false,
selected: u64 = 0,
last: Stop = .{},
runs: bool = false,
/// The answer last sent, for a debugger that wants it again.
sent: std.ArrayList(u8) = .empty,

const pid = 1;

/// Answers until the session ends.
pub fn serve(s: *Server) Error!End {
    var reader: packet.Reader = .{ .max_len = s.opts.packet_size };
    defer reader.deinit(s.gpa);
    defer s.sent.deinit(s.gpa);
    var state: std.heap.ArenaAllocator = .init(s.gpa);
    defer state.deinit();
    while (true) {
        _ = state.reset(.retain_capacity);
        const item = reader.next(s.gpa, s.in) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.PacketTooLong => return error.ProtocolBroken,
            else => return .gone,
        };
        switch (item) {
            .packet => |data| {
                if (!s.quiet) try s.out.writeAll("+");
                if (try s.answer(state.allocator(), data)) |end| {
                    try s.out.flush();
                    return end;
                }
            },
            .bad => if (s.quiet) return error.ProtocolBroken else try s.out.writeAll("-"),
            .nak => if (!s.quiet) try packet.write(s.out, s.sent.items),
            .interrupt => if (s.runs) {
                s.runs = false;
                try s.stopped(state.allocator(), s.target.interrupt(s.target.ctx));
            },
            .ack, .notification => {},
        }
        try s.out.flush();
    }
}

fn reply(s: *Server, data: []const u8) Error!void {
    s.sent.clearRetainingCapacity();
    try s.sent.appendSlice(s.gpa, data);
    try packet.write(s.out, data);
}

fn replyFmt(s: *Server, arena: Allocator, comptime fmt: []const u8, args: anytype) Error!void {
    try s.reply(try arena.print(fmt, args));
}

const refused = "E01";

fn answer(s: *Server, arena: Allocator, data: []const u8) Error!?End {
    if (data.len == 0) {
        try s.reply("");
        return null;
    }
    const t = s.target;
    const rest = data[1..];
    switch (data[0]) {
        '?' => try s.stopped(arena, s.last),
        'q', 'Q' => try s.query(arena, data),
        'g' => {
            const buf = try arena.alloc(u8, 4096);
            const n = t.readRegs(t.ctx, s.current(), buf) orelse return s.refuse();
            try s.replyFmt(arena, "{x}", .{buf[0..n]});
        },
        'G' => {
            const buf = try arena.alloc(u8, rest.len / 2);
            const value = packet.unhex(buf, rest) orelse return s.refuse();
            try s.done(t.writeRegs(t.ctx, s.current(), value));
        },
        'H' => {
            if (rest.len < 2) return s.refuse();
            const id = stop.ThreadId.parse(rest[1..]) orelse return s.refuse();
            if (id.tid != 0 and id.tid != stop.ThreadId.all and !s.isThread(id.tid)) return s.refuse();
            if (rest[0] == 'g') s.selected = if (id.tid == stop.ThreadId.all) 0 else id.tid;
            try s.reply("OK");
        },
        'T' => {
            const id = stop.ThreadId.parse(rest) orelse return s.refuse();
            try s.done(s.isThread(id.tid));
        },
        'm', 'x' => {
            if (data[0] == 'x' and !s.opts.binary_read) {
                try s.reply("");
                return null;
            }
            const addr, const len = pair(rest) orelse return s.refuse();
            const most = if (data[0] == 'x') s.opts.packet_size else (s.opts.packet_size - 1) / 2;
            const buf = try arena.alloc(u8, @min(len, most));
            if (!t.readMemory(t.ctx, addr, buf)) return s.refuse();
            if (data[0] == 'm') {
                try s.replyFmt(arena, "{x}", .{buf});
            } else {
                var text: Io.Writer.Allocating = .init(arena);
                text.writer.writeByte('b') catch return error.OutOfMemory;
                packet.writeEscaped(&text.writer, buf) catch return error.OutOfMemory;
                try s.reply(text.written());
            }
        },
        'M' => {
            const where, const hex = std.mem.cutScalar(u8, rest, ':') orelse return s.refuse();
            const addr, const len = pair(where) orelse return s.refuse();
            const buf = try arena.alloc(u8, hex.len / 2);
            const value = packet.unhex(buf, hex) orelse return s.refuse();
            if (value.len != len) return s.refuse();
            try s.done(t.writeMemory(t.ctx, addr, value));
        },
        'Z', 'z' => {
            if (rest.len < 3 or rest[0] < '0' or rest[0] > '4') {
                try s.reply("");
                return null;
            }
            const addr, const size = pair(rest[2..]) orelse return s.refuse();
            try s.done(t.trap(t.ctx, @fromBackingInt(rest[0]), data[0] == 'Z', addr, size));
        },
        'v' => try s.verb(arena, data),
        'D' => {
            try s.reply("OK");
            return .detached;
        },
        'k' => return .killed,
        else => try s.reply(""),
    }
    return null;
}

fn refuse(s: *Server) Error!?End {
    try s.reply(refused);
    return null;
}

fn done(s: *Server, ok: bool) Error!void {
    try s.reply(if (ok) "OK" else refused);
}

fn isThread(s: *Server, id: u64) bool {
    return std.mem.findScalar(u64, s.target.threads(s.target.ctx), id) != null;
}

fn current(s: *Server) u64 {
    return if (s.selected == 0) s.last.thread else s.selected;
}

/// `ADDR,LENGTH`.
fn pair(text: []const u8) ?struct { u64, u64 } {
    const a, const b = std.mem.cutScalar(u8, text, ',') orelse return null;
    return .{ packet.number(a) orelse return null, packet.number(b) orelse return null };
}

fn threadId(s: *Server, thread: u64) stop.ThreadId {
    return .{ .pid = if (s.multiprocess) pid else 0, .tid = thread };
}

fn query(s: *Server, arena: Allocator, data: []const u8) Error!void {
    if (std.mem.startsWith(u8, data, "qSupported")) {
        s.multiprocess = s.opts.multiprocess and std.mem.find(u8, data, "multiprocess+") != null;
        try s.replyFmt(arena, "PacketSize={x};qXfer:features:read+{s}{s}{s}", .{
            s.opts.packet_size,
            if (s.opts.no_ack) ";QStartNoAckMode+" else "",
            if (s.opts.multiprocess) ";multiprocess+" else "",
            if (s.opts.binary_read) ";binary-upload+" else "",
        });
    } else if (std.mem.eql(u8, data, "QStartNoAckMode") and s.opts.no_ack) {
        try s.reply("OK");
        s.quiet = true;
    } else if (std.mem.cutPrefix(u8, data, "qXfer:features:read:")) |r| {
        const name, const range = std.mem.cutScalar(u8, r, ':') orelse return s.reply(refused);
        const off, const len = pair(range) orelse return s.reply(refused);
        if (!std.mem.eql(u8, name, "target.xml")) return s.reply(refused);
        const text = s.target.description;
        if (off >= text.len) return s.reply("l");
        const part = text[@intCast(off)..][0..@intCast(@min(len, text.len - off))];
        var out: Io.Writer.Allocating = .init(arena);
        out.writer.writeByte(if (off + part.len < text.len) 'm' else 'l') catch return error.OutOfMemory;
        packet.writeEscaped(&out.writer, part) catch return error.OutOfMemory;
        try s.reply(out.written());
    } else if (std.mem.eql(u8, data, "qfThreadInfo")) {
        var out: Io.Writer.Allocating = .init(arena);
        for (s.target.threads(s.target.ctx), 0..) |t, i| {
            out.writer.print("{c}{f}", .{ @as(u8, if (i == 0) 'm' else ','), s.threadId(t) }) catch return error.OutOfMemory;
        }
        try s.reply(out.written());
    } else if (std.mem.eql(u8, data, "qsThreadInfo")) {
        try s.reply("l");
    } else if (std.mem.eql(u8, data, "qC")) {
        try s.replyFmt(arena, "QC{f}", .{s.threadId(s.current())});
    } else if (std.mem.startsWith(u8, data, "qAttached")) {
        try s.reply("1");
    } else try s.reply("");
}

fn verb(s: *Server, arena: Allocator, data: []const u8) Error!void {
    if (std.mem.eql(u8, data, "vCont?")) return s.reply("vCont;c;C;s;S;r");
    const text = std.mem.cutPrefix(u8, data, "vCont;") orelse return s.reply("");
    var actions: std.ArrayList(Action) = .empty;
    var it = std.mem.splitScalar(u8, text, ';');
    while (it.next()) |a| try actions.append(arena, action(a) orelse return s.reply(refused));
    s.selected = 0;
    switch (s.target.resumeWith(s.target.ctx, actions.items)) {
        .stopped => |why| try s.stopped(arena, why),
        .exited => |code| if (s.multiprocess) try s.replyFmt(arena, "W{x:0>2};process:{x}", .{ code, pid }) else try s.replyFmt(arena, "W{x:0>2}", .{code}),
        .runs => s.runs = true,
    }
}

fn action(text: []const u8) ?Action {
    const what, const who = std.mem.cutScalar(u8, text, ':') orelse .{ text, "" };
    var thread: ?u64 = null;
    if (who.len != 0) {
        const t = stop.ThreadId.parse(who) orelse return null;
        if (t.tid != stop.ThreadId.all) thread = t.tid;
    }
    if (what.len == 0) return null;
    const do: Client.Action.Do = switch (what[0]) {
        'c' => .go,
        's' => .step,
        'C' => .{ .go_with = std.fmt.parseInt(u8, what[1..], 16) catch return null },
        'r' => blk: {
            const start, const end = pair(what[1..]) orelse return null;
            break :blk .{ .step_range = .{ .start = start, .end = end } };
        },
        else => return null,
    };
    return .{ .do = do, .thread = thread };
}

fn stopped(s: *Server, arena: Allocator, why: Stop) Error!void {
    s.last = why;
    var out: Io.Writer.Allocating = .init(arena);
    s.writeStop(arena, &out.writer, why) catch return error.OutOfMemory;
    try s.reply(out.written());
}

fn writeStop(s: *Server, arena: Allocator, w: *Io.Writer, why: Stop) !void {
    try w.print("T{x:0>2}thread:{f};", .{ @backingInt(why.signal), s.threadId(why.thread) });
    switch (why.reason) {
        .none => {},
        .software_breakpoint => try w.writeAll("swbreak:;"),
        .hardware_breakpoint => try w.writeAll("hwbreak:;"),
        .libraries => try w.writeAll("library:;"),
        .watch => |x| try w.print("{s}:{x};", .{ switch (x.kind) {
            .write => "watch",
            .read => "rwatch",
            .access => "awatch",
        }, x.addr }),
    }
    if (s.opts.stop_regs.len == 0) return;
    const buf = try arena.alloc(u8, 4096);
    const n = s.target.readRegs(s.target.ctx, why.thread, buf) orelse return;
    for (s.opts.stop_regs) |r| {
        if (r.offset + r.size <= n) try w.print("{x}:{x};", .{ r.number, buf[r.offset..][0..r.size] });
    }
}
