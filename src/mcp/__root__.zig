//! The Model Context Protocol, the server's side: `Server` lists and calls
//! tools for clients of both eras, on `jsonrpc`'s messages; `Lines` is
//! the stdio framing.

pub const Server = @import("Server.zig");
const rstd = @import("rstd");
pub const Lines = rstd.acp.Lines;

test {
    _ = Server;
    _ = Lines;
}
