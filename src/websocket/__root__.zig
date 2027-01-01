//! WebSocket (RFC 6455) for both sides, over `std.Io`'s readers and
//! writers: `Reader` reads frames into whole messages, `frame` writes them,
//! `handshake` reads a request (which `std.http.Server` answers) and makes
//! a client's. `std.http.Server`'s own reader takes no fragments and no
//! message longer than its buffer, and writes no masked frames.

pub const frame = @import("frame.zig");
pub const handshake = @import("handshake.zig");
pub const Reader = @import("Reader.zig");

pub const Opcode = frame.Opcode;

test {
    _ = frame;
    _ = handshake;
    _ = Reader;
}
