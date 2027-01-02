//! The time zone of this computer. Windows answers for its own zone; on other
//! systems, the link `/etc/localtime` names a zone of the IANA database.
const std = @import("std");
const sysinfo = @import("builtin");
const rstd = @import("rstd");

const windows = sysinfo.target.os.tag == .windows;

/// Seconds that local time is ahead of Universal Time, at a time in seconds
/// since the start of 1970, by the rules of Windows; 0 on other systems, where
/// `name` names the zone instead.
pub fn offsetAt(seconds: f64) f64 {
    if (comptime windows) return rstd.windows.local_time.offsetAt(seconds);
    return 0;
}

/// The IANA name of the zone of this computer, such as `America/Chicago`:
/// the end of the target of `/etc/localtime`, after `zoneinfo/`. Null on
/// Windows, or where that is not such a link.
pub fn name(io: std.Io, buffer: []u8) ?[]const u8 {
    if (comptime windows) return null;
    const count = std.Io.Dir.readLinkAbsolute(io, "/etc/localtime", buffer) catch return null;
    return nameOfLink(buffer[0..count]);
}

/// The zone name at the end of a link into a `zoneinfo` folder.
pub fn nameOfLink(target: []const u8) ?[]const u8 {
    const mark = "zoneinfo/";
    const at = std.mem.findLast(u8, target, mark) orelse return null;
    const zone = target[at + mark.len ..];
    return if (zone.len > 0) zone else null;
}

test {
    _ = @import("_test/computer.zig");
}
