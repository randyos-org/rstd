//! Windows kernel dumps (`MEMORY.DMP`): the memory of an x64 machine kept in
//! a file as Windows stopped at a bug check, or as a debugger wrote it.

pub const bugcheck = @import("bugcheck.zig");
pub const format = @import("format.zig");
pub const paging = @import("paging.zig");
pub const physical = @import("physical.zig");
pub const Dump = @import("Dump.zig");
pub const Space = @import("Space.zig");
/// Makes a dump for the tests of what reads them, here and elsewhere.
pub const Writer = @import("_test/Writer.zig");

test {
    _ = bugcheck;
    _ = format;
    _ = paging;
    _ = physical;
    _ = Dump;
    _ = Space;
    _ = Writer;
    _ = @import("_test/kerneldump.zig");
    _ = @import("_test/small.zig");
}
