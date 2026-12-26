//! The gdb remote serial protocol (the manual of gdb 17, appendix E;
//! sourceware.org/gdb/current/onlinedocs/gdb.html/Remote-Protocol.html),
//! as a debugger speaks it to a stub over any stream of bytes: `packet`
//! is the framing, `stop` what a stub says when the target stops,
//! `target` the description of its registers, `x64` those registers in an
//! x64 block, `Client` the debugger's side of a connection, and `Server` a
//! stub's side of one for a target the caller gives. All-stop only: while
//! the target runs, nothing is asked.

pub const packet = @import("packet.zig");
pub const stop = @import("stop.zig");
pub const target = @import("target.zig");
pub const x64 = @import("x64.zig");
pub const Client = @import("Client.zig");
pub const Server = @import("Server.zig");

test {
    _ = @import("_test/packet.zig");
    _ = @import("_test/stop.zig");
    _ = @import("_test/target.zig");
    _ = @import("_test/x64.zig");
    _ = @import("_test/connection.zig");
}
