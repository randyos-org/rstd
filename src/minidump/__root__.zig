//! Windows minidumps (`.dmp`): the state of a process kept in a file. Ported
//! from the RAD Debugger's `minidump` layer and the reading half of its Open
//! Crash Dump at d33d0a49 (MIT; Epic Games Tools).

pub const format = @import("format.zig");
pub const Dump = @import("Dump.zig");

test {
    _ = format;
    _ = Dump;
    _ = @import("_test/minidump.zig");
}
