//! The Model Context Protocol, the server's side: `Server` lists and calls
//! tools for clients of both eras, on `lsp.jsonrpc`'s messages; `Lines` is
//! the stdio framing.

pub const Server = @import("Server.zig");
pub const Lines = @import("Lines.zig");

test {
    _ = Server;
    _ = Lines;
}
