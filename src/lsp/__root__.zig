//! What a client of the Language Server Protocol needs of it: the base
//! protocol's framing, JSON-RPC 2.0 messages, and the protocol's types
//! (positions in UTF-16, ranges, text changes, diagnostics, file URIs).

pub const base = @import("base.zig");
pub const jsonrpc = @import("jsonrpc.zig");
pub const types = @import("types.zig");

test {
    _ = base;
    _ = jsonrpc;
    _ = types;
}
