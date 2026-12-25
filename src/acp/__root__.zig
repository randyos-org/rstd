//! The Agent Client Protocol (agentclientprotocol.com; version 1, schema
//! 1.39.1), the client's side, as an editor speaks it to an agent it
//! starts: `types` are the protocol's, `Client` one connection's
//! requests, answers and events, and `Session` what a client shows of a
//! session. The messages are `lsp.jsonrpc`'s and the framing a message a
//! line, `mcp.Lines`; the process is the caller's.

pub const types = @import("types.zig");
pub const options = @import("options.zig");
pub const updates = @import("updates.zig");
pub const sessions = @import("sessions.zig");
pub const Client = @import("Client.zig");
pub const Session = @import("Session.zig");
pub const Lines = @import("../mcp/Lines.zig");

test {
    _ = types;
    _ = options;
    _ = updates;
    _ = sessions;
    _ = Client;
    _ = Session;
    _ = @import("_test/fake_agent.zig");
}
