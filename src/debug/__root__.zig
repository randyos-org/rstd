const sysinfo = @import("builtin");
const std = @import("std");

/// Hot reload: a build of a library loaded in place of the older one.
pub const reload = @import("reload/__root__.zig");
/// A type's layout as data, for what two compilations share.
pub const layout = @import("layout/__root__.zig");
/// The part of PDB that hot reload reads.
pub const pdb = @import("pdb/__root__.zig");

pub const debug = sysinfo.optimize == .debug;

pub fn assertMsg(condition: bool, msg: []const u8) void {
    if (debug and !condition) {
        std.debug.panic("assertion failed: {s}", .{msg});
    }
}

test {
    _ = layout;
    _ = pdb;
    _ = reload;
}
