//! What a stub says when the target stops: the answer to `?` and to what
//! resumes the target.

const std = @import("std");
const packet = @import("packet.zig");

/// A thread, with its process where the two agreed on `multiprocess`.
/// Nothing said is 0, which means any; -1, all, is `all`.
pub const ThreadId = struct {
    pid: u64 = 0,
    tid: u64 = 0,

    pub const all = std.math.maxInt(u64);

    /// `p1.2`, `p1`, or `2`.
    pub fn parse(text: []const u8) ?ThreadId {
        if (!std.mem.startsWith(u8, text, "p")) return .{ .tid = part(text) orelse return null };
        const pid, const tid = std.mem.cutScalar(u8, text[1..], '.') orelse return .{ .pid = part(text[1..]) orelse return null, .tid = all };
        return .{ .pid = part(pid) orelse return null, .tid = part(tid) orelse return null };
    }

    fn part(text: []const u8) ?u64 {
        return if (std.mem.eql(u8, text, "-1")) all else packet.number(text);
    }

    pub fn format(id: ThreadId, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (id.pid != 0) {
            try w.writeByte('p');
            try number(w, id.pid);
            try w.writeByte('.');
        }
        try number(w, id.tid);
    }

    fn number(w: *std.Io.Writer, n: u64) std.Io.Writer.Error!void {
        if (n == all) try w.writeAll("-1") else try w.print("{x}", .{n});
    }

    pub fn eql(a: ThreadId, b: ThreadId) bool {
        return a.pid == b.pid and a.tid == b.tid;
    }
};

pub const Watch = enum { write, read, access };

/// Why the target stopped, where the stub says more than the signal.
pub const Reason = union(enum) {
    none,
    software_breakpoint,
    hardware_breakpoint,
    /// A data breakpoint's address was touched, `addr` where.
    watch: struct { kind: Watch, addr: u64 },
    /// The list of the libraries loaded changed.
    libraries,
};

/// A register that came with the stop, its value in hexadecimal.
pub const Register = struct { number: u64, hex: []const u8 };

pub const Signal = enum(u8) { int = 2, trap = 5, _ };

/// The strings are parts of the packet given to `parse`.
pub const Reply = union(enum) {
    stopped: struct {
        signal: Signal,
        thread: ?ThreadId = null,
        reason: Reason = .none,
        /// The pairs after the signal, for `registers`.
        pairs: []const u8 = "",
    },
    exited: struct { code: u64, pid: ?u64 = null },
    killed: struct { signal: Signal, pid: ?u64 = null },
    /// `N`: nothing that was resumed is left.
    nothing_left,
    /// `O`: what the target wrote, in hexadecimal; the target runs on.
    output: []const u8,

    /// The registers a stop brought.
    pub fn registers(r: Reply) Registers {
        return .{ .pairs = std.mem.splitScalar(u8, switch (r) {
            .stopped => |s| s.pairs,
            else => "",
        }, ';') };
    }
};

pub const Registers = struct {
    pairs: std.mem.SplitIterator(u8, .scalar),

    pub fn next(it: *Registers) ?Register {
        while (it.pairs.next()) |pair| {
            const name, const value = std.mem.cutScalar(u8, pair, ':') orelse continue;
            return .{ .number = packet.number(name) orelse continue, .hex = value };
        }
        return null;
    }
};

/// Null for what is no stop reply.
pub fn parse(data: []const u8) ?Reply {
    if (data.len == 0) return null;
    const rest = data[1..];
    switch (data[0]) {
        'S', 'T' => {
            if (rest.len < 2) return null;
            var out: Reply = .{ .stopped = .{ .signal = signal(rest[0..2]) orelse return null, .pairs = rest[2..] } };
            var pairs = std.mem.splitScalar(u8, rest[2..], ';');
            while (pairs.next()) |pair| {
                const name, const value = std.mem.cutScalar(u8, pair, ':') orelse continue;
                const key = std.meta.stringToEnum(Key, name) orelse continue;
                switch (key) {
                    .thread => out.stopped.thread = ThreadId.parse(value),
                    .swbreak => out.stopped.reason = .software_breakpoint,
                    .hwbreak => out.stopped.reason = .hardware_breakpoint,
                    .library => out.stopped.reason = .libraries,
                    .watch, .rwatch, .awatch => out.stopped.reason = .{ .watch = .{
                        .kind = switch (key) {
                            .watch => .write,
                            .rwatch => .read,
                            else => .access,
                        },
                        .addr = packet.number(value) orelse continue,
                    } },
                }
            }
            return out;
        },
        'W', 'X' => {
            const code, const more = std.mem.cutScalar(u8, rest, ';') orelse .{ rest, "" };
            const pid = if (std.mem.cutPrefix(u8, more, "process:")) |p| packet.number(p) else null;
            if (data[0] == 'W') return .{ .exited = .{ .code = packet.number(code) orelse return null, .pid = pid } };
            return .{ .killed = .{ .signal = signal(code) orelse return null, .pid = pid } };
        },
        'N' => return if (rest.len == 0) .nothing_left else null,
        // `OK` is no output: `K` is no hexadecimal digit
        'O' => {
            for (rest) |c| if (!std.ascii.isHex(c)) return null;
            return .{ .output = rest };
        },
        else => return null,
    }
}

const Key = enum { thread, swbreak, hwbreak, library, watch, rwatch, awatch };

fn signal(text: []const u8) ?Signal {
    return @fromBackingInt(std.fmt.parseInt(u8, text, 16) catch return null);
}
