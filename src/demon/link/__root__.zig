//! A debugger and the programs it debugs on two machines: the operations of
//! `rstd.demon.Demon` over a connection, asked for by one end and carried
//! out by the other, which lets in who proves a secret (`handshake`). Not a
//! port: the RAD Debugger's `raddbg_server` has the same shape, without the
//! secret.

pub const codec = @import("codec.zig");
pub const handshake = @import("handshake.zig");
pub const messages = @import("messages.zig");

test {
    _ = @import("_test/handshake.zig");
    _ = @import("_test/messages.zig");
}
