//! Time zones from the IANA Time Zone Database: read from its source file
//! (`tzdata.zi`, bundled, or a newer release fetched and kept), compiled into
//! the times at which the clocks change, and looked up for a scalar or a
//! `@Vector` of times; and the zone of this computer.

pub const constants = @import("constants.zig");
pub const rule_time = @import("rule_time.zig");
pub const compile = @import("compile.zig");
pub const Zones = @import("Zones.zig");
pub const Update = @import("Update.zig");
pub const computer = @import("computer.zig");
pub const zone = @import("zone.zig");

pub const Zone = zone.Zone;
pub const Fold = zone.Fold;
pub const AmbiguousError = zone.AmbiguousError;

test {
    _ = rule_time;
    _ = compile;
    _ = Zones;
    _ = Update;
    _ = computer;
    _ = zone;
}
