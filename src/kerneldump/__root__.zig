//! Windows kernel dumps (`MEMORY.DMP`): the memory of an x64 machine kept in
//! a file as Windows stopped at a bug check, or as a debugger wrote it.

pub const format = @import("format.zig");
pub const paging = @import("paging.zig");
pub const physical = @import("physical.zig");
pub const Space = @import("Space.zig");

test {
    _ = format;
    _ = paging;
    _ = physical;
    _ = Space;
}
