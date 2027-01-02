//! A console server of our own, in the place of the host that Windows starts
//! for a pseudo console (`conhost.exe`, or microsoft/terminal's
//! `OpenConsole.exe`): what the console driver sends (`messages`, `calls`,
//! `bodies`), its handles and control calls (`Driver`), and a server on a
//! thread of this process whose screen is `rstd.vt`'s (`Server`, only with
//! `-Dvt`). The protocol has no documentation. It was read in
//! microsoft/terminal, whose files and commit are in `upstream.txt` and
//! watched by `tools/conserver-upstream.sh`; none of its code is here.
//!
//! `rstd.pty` has it as the host `server`. The design and the steps
//! are RIPTIDE's (chasingdaylight/riptide#572, `docs/design.md`, "The console
//! server").

pub const Driver = @import("Driver.zig");
pub const Request = @import("Request.zig");
pub const Server = @import("Server.zig");
pub const bodies = @import("bodies.zig");
pub const calls = @import("calls.zig");
pub const ctrl = @import("ctrl.zig");
pub const messages = @import("messages.zig");

const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    zigstd.testRefAllDecls(@This());
}
