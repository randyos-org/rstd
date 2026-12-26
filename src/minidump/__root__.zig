//! Windows minidumps (`.dmp`): the state of a process kept in a file. Ported
//! from the RAD Debugger's `minidump` layer and the reading half of its Open
//! Crash Dump at d33d0a49 (MIT; Epic Games Tools).
//! The writer is rstd's own.

pub const format = @import("format.zig");
pub const Dump = @import("Dump.zig");
pub const Writer = @import("Writer.zig");

test {
    _ = format;
    _ = Dump;
    _ = Writer;
    _ = @import("_test/minidump.zig");
    _ = @import("_test/writer.zig");
}
