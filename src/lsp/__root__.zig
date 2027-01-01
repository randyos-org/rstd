//! What a client of the Language Server Protocol needs of it: the base
//! protocol's framing (its JSON-RPC 2.0 messages are `rstd.jsonrpc`'s), the protocol's types
//! (positions in UTF-16, ranges, text changes, diagnostics, file URIs),
//! the answers of the language features an editor shows, semantic tokens,
//! the places, symbols and edits that move about code, and code actions.

pub const actions = @import("actions.zig");
pub const base = @import("base.zig");
pub const features = @import("features.zig");
pub const navigation = @import("navigation.zig");
pub const tokens = @import("tokens.zig");
pub const types = @import("types.zig");

test {
    _ = actions;
    _ = base;
    _ = features;
    _ = navigation;
    _ = tokens;
    _ = types;
}
