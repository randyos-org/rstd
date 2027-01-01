//! WebSocket's frames written (RFC 6455, section 5.2): a frame's header
//! and its payload, masked by a client and unmasked by a server.

const std = @import("std");

const Writer = std.Io.Writer;

pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

/// The longest payload of a control frame (section 5.5).
pub const max_control = 125;

/// Close codes (section 7.4.1).
pub const close_normal: u16 = 1000;
pub const close_going_away: u16 = 1001;
pub const close_protocol_error: u16 = 1002;
pub const close_invalid_data: u16 = 1007;
pub const close_policy: u16 = 1008;
pub const close_too_big: u16 = 1009;

/// Writes one frame of `payload`, not flushed. A client gives `mask`, a
/// fresh random key for each frame (section 5.3); a server gives none.
pub fn write(out: *Writer, op: Opcode, fin: bool, payload: []const u8, mask: ?[4]u8) Writer.Error!void {
    try out.writeByte(@as(u8, if (fin) 0x80 else 0) | @as(u8, @backingInt(op)));
    const m: u8 = if (mask != null) 0x80 else 0;
    switch (payload.len) {
        0...125 => try out.writeByte(m | @as(u8, @intCast(payload.len))),
        126...0xffff => {
            try out.writeByte(m | 126);
            try out.writeInt(u16, @intCast(payload.len), .big);
        },
        else => {
            try out.writeByte(m | 127);
            try out.writeInt(u64, payload.len, .big);
        },
    }
    const key = mask orelse return out.writeAll(payload);
    try out.writeAll(&key);
    var buf: [512]u8 = undefined;
    var at: usize = 0;
    while (at < payload.len) {
        const n = @min(buf.len, payload.len - at);
        @memcpy(buf[0..n], payload[at..][0..n]);
        apply(buf[0..n], key, at);
        try out.writeAll(buf[0..n]);
        at += n;
    }
}

/// Writes a close frame with `code` and `reason` (cut to fit), not flushed.
pub fn writeClose(out: *Writer, code: ?u16, reason: []const u8, mask: ?[4]u8) Writer.Error!void {
    const c = code orelse return write(out, .close, true, "", mask);
    var buf: [max_control]u8 = undefined;
    std.mem.writeInt(u16, buf[0..2], c, .big);
    var n = @min(reason.len, max_control - 2);
    // not within a character
    while (n < reason.len and n > 0 and reason[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(buf[2..][0..n], reason[0..n]);
    return write(out, .close, true, buf[0 .. 2 + n], mask);
}

/// Masks or unmasks `data`, which starts `offset` bytes into its payload
/// (section 5.3; the same both ways).
pub fn apply(data: []u8, key: [4]u8, offset: usize) void {
    for (data, offset..) |*b, i| b.* ^= key[i & 3];
}
