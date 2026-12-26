//! A debugger and the programs it debugs on two machines: the operations of
//! `rstd.demon.Demon` over a connection, asked for by a `Client` and carried
//! out by a stub, a program that runs a `Host` over a `Server.Target`. The
//! host listens on 127.0.0.1 and nowhere else, and lets in who proves a
//! secret (`handshake`); from another machine it is reached through a
//! tunnel, such as SSH's, which also encrypts. Not a port: the RAD
//! Debugger's `raddbg_server` has the same shape, without the secret.

pub const codec = @import("codec.zig");
pub const handshake = @import("handshake.zig");
pub const messages = @import("messages.zig");
pub const Client = @import("Client.zig");
pub const Host = @import("Host.zig");
pub const Link = @import("Link.zig");
pub const Server = @import("Server.zig");

test {
    _ = @import("_test/handshake.zig");
    _ = @import("_test/messages.zig");
    _ = @import("_test/connection.zig");
    _ = @import("_test/socket.zig");
}
