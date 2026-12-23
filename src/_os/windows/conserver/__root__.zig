//! A console server of our own, in the place of the host that Windows starts
//! for a pseudo console (`conhost.exe`, or microsoft/terminal's
//! `OpenConsole.exe`): what the console driver sends (`messages`, `calls`,
//! `bodies`), and its handles and control calls (`Driver`). The protocol has no documentation. It was read in
//! microsoft/terminal, whose files and commit are in `upstream.txt` and
//! watched by `tools/conserver-upstream.sh`; none of its code is here.
//!
//! Not finished, and nothing in rstd uses it yet; the design and the steps
//! are RIPTIDE's (chasingdaylight/riptide#572, `docs/design.md`, "The console
//! server").

pub const Driver = @import("Driver.zig");
pub const bodies = @import("bodies.zig");
pub const calls = @import("calls.zig");
pub const messages = @import("messages.zig");

const zigstd = @import("../../../zigstd.zig");

test {
    zigstd.testRefAllDecls(@This());
}
