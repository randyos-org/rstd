//! What a client of the Language Server Protocol needs of it: the base
//! protocol's framing, JSON-RPC 2.0 messages, the protocol's types
//! (positions in UTF-16, ranges, text changes, diagnostics, file URIs),
//! the answers of the language features an editor shows, and semantic
//! tokens.

pub const base = @import("base.zig");
pub const features = @import("features.zig");
pub const jsonrpc = @import("jsonrpc.zig");
pub const tokens = @import("tokens.zig");
pub const types = @import("types.zig");

test {
    _ = base;
    _ = features;
    _ = jsonrpc;
    _ = tokens;
    _ = types;
}
