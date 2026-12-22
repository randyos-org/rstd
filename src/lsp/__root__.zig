//! What a client of the Language Server Protocol needs of it: the base
//! protocol's framing and JSON-RPC 2.0 messages.

pub const base = @import("base.zig");
pub const jsonrpc = @import("jsonrpc.zig");

test {
    _ = base;
    _ = jsonrpc;
}
