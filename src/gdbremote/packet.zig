//! The framing of the gdb remote protocol: `$data#checksum`, with `}`
//! before a byte that would be read as framing, runs of one byte written
//! short (`0*"`), `%` in place of `$` for a notification, and `+` or `-`
//! for a packet that came well or badly, while the two still say so.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// What a debugger sends, outside of any packet, to stop the target.
pub const interrupt = 0x03;
/// The byte before an escaped one, which is itself with `escape_bit` turned.
pub const escape = '}';
const escape_bit = 0x20;
/// What a run's count is written above.
const run_bias = 29;

pub fn checksum(data: []const u8) u8 {
    var sum: u8 = 0;
    for (data) |c| sum +%= c;
    return sum;
}

fn needsEscape(c: u8) bool {
    return switch (c) {
        '$', '#', '*', escape => true,
        else => false,
    };
}

/// `data` as binary within a packet.
pub fn writeEscaped(w: *Io.Writer, data: []const u8) Io.Writer.Error!void {
    for (data) |c| {
        if (needsEscape(c)) try w.writeAll(&.{ escape, c ^ escape_bit }) else try w.writeByte(c);
    }
}

/// The bytes `data` takes written by `writeEscaped`.
pub fn escapedLen(data: []const u8) usize {
    var n = data.len;
    for (data) |c| n += @intFromBool(needsEscape(c));
    return n;
}

/// One packet around `data`, whose binary parts are escaped already.
pub fn write(w: *Io.Writer, data: []const u8) Io.Writer.Error!void {
    try w.print("${s}#{x:0>2}", .{ data, checksum(data) });
}

/// What came: the data valid until the next.
pub const Item = union(enum) {
    /// `+`: the last packet came well.
    ack,
    /// `-`: it did not, and is to be sent again.
    nak,
    interrupt,
    packet: []const u8,
    notification: []const u8,
    /// A packet whose checksum is wrong, or whose text breaks the rules.
    bad,
};

pub const Error = Allocator.Error || Io.Reader.Error || error{
    /// Longer than `max_len`.
    PacketTooLong,
};

pub const Reader = struct {
    data: std.ArrayList(u8) = .empty,
    max_len: usize = 1 << 20,

    pub fn deinit(r: *Reader, gpa: Allocator) void {
        r.data.deinit(gpa);
    }

    /// The next thing read from `in`. Bytes between packets that mean
    /// nothing are passed over.
    pub fn next(r: *Reader, gpa: Allocator, in: *Io.Reader) Error!Item {
        while (true) switch (try in.takeByte()) {
            '+' => return .ack,
            '-' => return .nak,
            interrupt => return .interrupt,
            '$' => return if (try r.body(gpa, in)) .{ .packet = r.data.items } else .bad,
            '%' => return if (try r.body(gpa, in)) .{ .notification = r.data.items } else .bad,
            else => {},
        };
    }

    /// Reads up to the checksum's end; false where the packet is bad.
    fn body(r: *Reader, gpa: Allocator, in: *Io.Reader) Error!bool {
        r.data.clearRetainingCapacity();
        var sum: u8 = 0;
        var good = true;
        while (true) {
            const c = try in.takeByte();
            switch (c) {
                '#' => break,
                // the packet before was cut off
                '$' => {
                    r.data.clearRetainingCapacity();
                    sum = 0;
                    good = true;
                    continue;
                },
                else => {},
            }
            sum +%= c;
            switch (c) {
                escape => {
                    const e = try in.takeByte();
                    sum +%= e;
                    try r.data.append(gpa, e ^ escape_bit);
                },
                '*' => {
                    const count = try in.takeByte();
                    sum +%= count;
                    if (count < run_bias + 3 or count > 126 or r.data.items.len == 0) {
                        good = false;
                    } else {
                        try r.data.appendNTimes(gpa, r.data.items[r.data.items.len - 1], count - run_bias);
                    }
                },
                else => try r.data.append(gpa, c),
            }
            if (r.data.items.len > r.max_len) return error.PacketTooLong;
        }
        const digits = try in.takeArray(2);
        const said = std.fmt.parseInt(u8, digits, 16) catch return false;
        return good and said == sum;
    }
};

/// The bytes that hexadecimal `text` says; null where it is not that, or
/// is longer than `out`.
pub fn unhex(out: []u8, text: []const u8) ?[]u8 {
    if (text.len % 2 != 0 or text.len / 2 > out.len) return null;
    return std.fmt.hexToBytes(out, text) catch null;
}

/// A number written in hexadecimal, as the protocol writes addresses.
pub fn number(text: []const u8) ?u64 {
    if (text.len == 0) return null;
    for (text) |c| if (!std.ascii.isHex(c)) return null;
    return std.fmt.parseInt(u64, text, 16) catch null;
}
