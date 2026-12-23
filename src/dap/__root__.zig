//! The Debug Adapter Protocol (microsoft.github.io/debug-adapter-protocol;
//! version 1.71, tagged v1.71.0 on 2026-02-06), the client's side, as an
//! editor speaks it to a debug adapter it starts: `messages` are the
//! protocol's requests, responses and events, `types` what a client reads
//! from the answers, `events` the events it acts on, and `Client` one
//! connection's requests and what the adapter's messages mean. The
//! framing is the Language Server Protocol's (`lsp.base`, a
//! `Content-Length` header before each body); the process is the caller's.

pub const base = @import("../lsp/base.zig");
pub const messages = @import("messages.zig");
pub const types = @import("types.zig");
pub const events = @import("events.zig");
pub const Client = @import("Client.zig");

test {
    _ = messages;
    _ = types;
    _ = events;
    _ = Client;
    _ = @import("_test/stream.zig");
}
