//! WebSocket's frames read (RFC 6455, section 5): frames in, whole
//! messages out, of any length up to `max_message`, their fragments
//! joined, and the control frames given as they come, between fragments
//! too. Which frames are taken depends on the side reading: a server takes
//! only masked frames, a client only unmasked ones (section 5.1). No
//! extension is agreed, so the reserved bits are refused.

const std = @import("std");
const rstd = @import("rstd");
const frame = rstd.websocket.frame;

const Allocator = std.mem.Allocator;
const Opcode = frame.Opcode;
const Reader = @This();

pub const Role = enum { server, client };

pub const Close = struct { code: ?u16 = null, reason: []const u8 = "" };

/// What came, valid until the next call.
pub const Event = union(enum) {
    text: []const u8,
    binary: []const u8,
    ping: []const u8,
    pong: []const u8,
    close: Close,
};

pub const Error = Allocator.Error || error{
    ReadFailed,
    EndOfStream,
    /// A frame the protocol does not allow; the connection is closed with
    /// `frame.close_protocol_error`.
    ProtocolError,
    /// Longer than `max_message`; closed with `frame.close_too_big`.
    MessageTooLong,
    /// A text message or a close's reason that is not UTF-8; closed with
    /// `frame.close_invalid_data`.
    InvalidUtf8,
};

pub const default_max_message = 64 << 20;

role: Role,
max_message: usize = default_max_message,
message: std.ArrayList(u8) = .empty,
/// The kind of the message whose fragments are being joined, until its last.
joining: ?Opcode = null,
control: [frame.max_control]u8 = undefined,

pub fn deinit(self: *Reader, gpa: Allocator) void {
    self.message.deinit(gpa);
}

/// The next message or control frame read from `in`.
pub fn next(self: *Reader, gpa: Allocator, in: *std.Io.Reader) Error!Event {
    if (self.joining == null) self.message.clearRetainingCapacity();
    while (true) {
        const h = (try in.takeArray(2)).*;
        if (h[0] & 0x70 != 0) return error.ProtocolError;
        const fin = h[0] & 0x80 != 0;
        const op: Opcode = @fromBackingInt(@as(u4, @truncate(h[0])));
        const masked = h[1] & 0x80 != 0;
        if (masked != (self.role == .server)) return error.ProtocolError;
        const len7 = h[1] & 0x7f;
        const len: u64 = switch (len7) {
            126 => try in.takeInt(u16, .big),
            127 => try in.takeInt(u64, .big),
            else => len7,
        };
        if (len >> 63 != 0) return error.ProtocolError;
        const key: [4]u8 = if (masked) (try in.takeArray(4)).* else @splat(0);
        switch (op) {
            .close, .ping, .pong => {
                if (!fin or len > frame.max_control) return error.ProtocolError;
                const p = self.control[0..@intCast(len)];
                try in.readSliceAll(p);
                frame.apply(p, key, 0);
                return switch (op) {
                    .ping => .{ .ping = p },
                    .pong => .{ .pong = p },
                    else => .{ .close = try closeOf(p) },
                };
            },
            .text, .binary, .continuation => {
                const kind = if (op == .continuation)
                    self.joining orelse return error.ProtocolError
                else if (self.joining != null) return error.ProtocolError else op;
                const start = self.message.items.len;
                if (len > self.max_message - start) return error.MessageTooLong;
                const n: usize = @intCast(len);
                try self.message.ensureUnusedCapacity(gpa, n);
                const dest = self.message.unusedCapacitySlice()[0..n];
                try in.readSliceAll(dest);
                frame.apply(dest, key, 0);
                self.message.items.len += n;
                if (!fin) {
                    self.joining = kind;
                    continue;
                }
                self.joining = null;
                const data = self.message.items;
                if (kind == .binary) return .{ .binary = data };
                if (!std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8;
                return .{ .text = data };
            },
            _ => return error.ProtocolError,
        }
    }
}

/// A close frame's payload: nothing, or a code and a reason (section 5.5.1).
fn closeOf(p: []const u8) Error!Close {
    if (p.len == 0) return .{};
    if (p.len == 1) return error.ProtocolError;
    const code = std.mem.readInt(u16, p[0..2], .big);
    // the codes an endpoint may send (section 7.4)
    const allowed = switch (code) {
        1000...1003, 1007...1014, 3000...4999 => true,
        else => false,
    };
    if (!allowed) return error.ProtocolError;
    const reason = p[2..];
    if (!std.unicode.utf8ValidateSlice(reason)) return error.InvalidUtf8;
    return .{ .code = code, .reason = reason };
}

/// The close code to answer `err` with.
pub fn closeCode(err: Error) ?u16 {
    return switch (err) {
        error.ProtocolError => frame.close_protocol_error,
        error.MessageTooLong => frame.close_too_big,
        error.InvalidUtf8 => frame.close_invalid_data,
        error.OutOfMemory, error.ReadFailed, error.EndOfStream => null,
    };
}

test {
    _ = @import("_test/Reader.zig");
}
