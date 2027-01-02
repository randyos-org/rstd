//! US time zones with daylight saving time, on j2ks (UTC), by the IANA Time
//! Zone Database (`time.tz`): the rules of each year as they were, and as they
//! are for the years to come. The conversions take a scalar or a `@Vector` of
//! times alike (`rstd.math.lanes`) and return that shape.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const iana = time.tz;
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;

pub const AmbiguousDstError = error{AmbiguousDst};

/// The fold of each time of type `T`: 0 for the first pass of the repeated
/// hour at the end of DST (DST), 1 for the second (standard time).
pub const Fold = iana.Fold;

pub const USTimeZone = struct {
    name: []const u8,
    std_name: []const u8,
    dst_name: []const u8,
    /// Standard time - UTC, in seconds (negative).
    std_offset: f64,
    /// Its zone in the database.
    zone: iana.Zone,

    /// A zone `std_offset_hr` hours west of UTC, named `XST` and `XDT` after
    /// the first letter of `name`, with the rules of `zone`.
    pub fn init(comptime name: []const u8, comptime std_offset_hr: comptime_int, zone: iana.Zone) USTimeZone {
        const basechar = [1]u8{comptime std.ascii.toUpper(name[0])};
        return .{
            .name = name,
            .std_name = basechar ++ "ST",
            .dst_name = basechar ++ "DT",
            .std_offset = -@as(f64, @abs(std_offset_hr)) * time.hr2sec,
            .zone = zone,
        };
    }

    /// 1 where DST is in effect at `t`, else 0; `t` is UTC when `is_utc`, else
    /// local. A local time in the repeated hour at the end of DST takes its
    /// `fold`; a null `fold` there is `error.AmbiguousDst`.
    pub fn isDst(tz: USTimeZone, t: anytype, is_utc: bool, fold: ?Fold(@TypeOf(t))) AmbiguousDstError!Real(@TypeOf(t)) {
        const F = Real(@TypeOf(t));
        const offset = try tz.utcOffset(t, is_utc, fold);
        return lanes.ofBool(f64, offset != splat(F, tz.std_offset));
    }

    /// Local time - UTC at `t`, in seconds; `is_utc` and `fold` as for `isDst`.
    pub fn utcOffset(tz: USTimeZone, t: anytype, is_utc: bool, fold: ?Fold(@TypeOf(t))) AmbiguousDstError!Real(@TypeOf(t)) {
        const utc = if (is_utc) @as(Real(@TypeOf(t)), t) else try tz.toUtcJ2ks(t, fold);
        return tz.zone.offsetAt(time.utcJ2ksToUnix(utc));
    }

    /// The name of the zone at one time `t`, as for `isDst`.
    pub fn tzName(tz: USTimeZone, t: f64, is_utc: bool, fold: ?u1) AmbiguousDstError![]const u8 {
        return if (try tz.isDst(t, is_utc, fold) > 0) tz.dst_name else tz.std_name;
    }

    /// The local time of `utc`, and its fold: 1 in the second pass of the
    /// repeated hour, else 0.
    pub fn fromUtcJ2ks(tz: USTimeZone, utc: anytype) struct { Real(@TypeOf(utc)), Fold(@TypeOf(utc)) } {
        const local, const fold = tz.zone.localOf(time.utcJ2ksToUnix(utc));
        return .{ time.unixToUtcJ2ks(local), fold };
    }

    /// The UTC time of `local`; `fold` as for `isDst`.
    pub fn toUtcJ2ks(tz: USTimeZone, local: anytype, fold: ?Fold(@TypeOf(local))) AmbiguousDstError!Real(@TypeOf(local)) {
        const unix = tz.zone.universalOf(time.utcJ2ksToUnix(local), fold) catch |err| switch (err) {
            error.Ambiguous => return error.AmbiguousDst,
        };
        return time.unixToUtcJ2ks(unix);
    }

    /// The older names.
    pub const fromUtc = USTimeZone.fromUtcJ2ks;
    pub const toUtc = USTimeZone.toUtcJ2ks;
};

/// The four zones of the contiguous US, found in a database.
pub const UsZones = struct {
    eastern: USTimeZone,
    central: USTimeZone,
    mountain: USTimeZone,
    pacific: USTimeZone,

    pub const FindError = error{ OutOfMemory, ZoneNotFound };

    pub fn init(arena: std.mem.Allocator, zones: *const iana.Zones) FindError!UsZones {
        return .{
            .eastern = .init("Eastern", 5, try find(arena, zones, "America/New_York")),
            .central = .init("Central", 6, try find(arena, zones, "America/Chicago")),
            .mountain = .init("Mountain", 7, try find(arena, zones, "America/Denver")),
            .pacific = .init("Pacific", 8, try find(arena, zones, "America/Los_Angeles")),
        };
    }

    fn find(arena: std.mem.Allocator, zones: *const iana.Zones, name: []const u8) FindError!iana.Zone {
        return .{ .named = try zones.find(arena, name) orelse return error.ZoneNotFound };
    }
};

pub const UsZonesError = UsZones.FindError;

/// The zones of `utcJ2ksToEasternJ2ks` and the like: built from the built-in
/// database on first use, or from the one last given to `useZoneDatabase`.
/// Never freed.
const shared = struct {
    var lock: std.atomic.Mutex = .unlocked;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    var zones: ?UsZones = null;

    fn get() UsZonesError!UsZones {
        while (!lock.tryLock()) std.atomic.spinLoopHint();
        defer lock.unlock();
        if (zones) |it| return it;
        const database = try iana.Zones.builtIn(arena.allocator());
        zones = try .init(arena.allocator(), &database);
        return zones.?;
    }
};

/// Makes `utcJ2ksToEasternJ2ks` and the like use the zones of `database`, such
/// as an update of the built-in one.
pub fn useZoneDatabase(database: *const iana.Zones) UsZonesError!void {
    while (!shared.lock.tryLock()) std.atomic.spinLoopHint();
    defer shared.lock.unlock();
    shared.zones = try .init(shared.arena.allocator(), database);
}

pub fn utcJ2ksToEasternJ2ks(utc: anytype) UsZonesError!Real(@TypeOf(utc)) {
    return (try shared.get()).eastern.fromUtcJ2ks(utc)[0];
}

pub fn utcJ2ksToCentralJ2ks(utc: anytype) UsZonesError!Real(@TypeOf(utc)) {
    return (try shared.get()).central.fromUtcJ2ks(utc)[0];
}

pub fn utcJ2ksToMountainJ2ks(utc: anytype) UsZonesError!Real(@TypeOf(utc)) {
    return (try shared.get()).mountain.fromUtcJ2ks(utc)[0];
}

pub fn utcJ2ksToPacificJ2ks(utc: anytype) UsZonesError!Real(@TypeOf(utc)) {
    return (try shared.get()).pacific.fromUtcJ2ks(utc)[0];
}

pub fn easternJ2ksToUtcJ2ks(local: anytype, fold: ?Fold(@TypeOf(local))) (UsZonesError || AmbiguousDstError)!Real(@TypeOf(local)) {
    return (try shared.get()).eastern.toUtcJ2ks(local, fold);
}

pub fn centralJ2ksToUtcJ2ks(local: anytype, fold: ?Fold(@TypeOf(local))) (UsZonesError || AmbiguousDstError)!Real(@TypeOf(local)) {
    return (try shared.get()).central.toUtcJ2ks(local, fold);
}

pub fn mountainJ2ksToUtcJ2ks(local: anytype, fold: ?Fold(@TypeOf(local))) (UsZonesError || AmbiguousDstError)!Real(@TypeOf(local)) {
    return (try shared.get()).mountain.toUtcJ2ks(local, fold);
}

pub fn pacificJ2ksToUtcJ2ks(local: anytype, fold: ?Fold(@TypeOf(local))) (UsZonesError || AmbiguousDstError)!Real(@TypeOf(local)) {
    return (try shared.get()).pacific.toUtcJ2ks(local, fold);
}

pub fn unixToCentralJ2ks(unix: anytype) UsZonesError!Real(@TypeOf(unix)) {
    return utcJ2ksToCentralJ2ks(time.unixToUtcJ2ks(unix));
}

/// The older names.
pub const utcToEastern = utcJ2ksToEasternJ2ks;
pub const utcToCentral = utcJ2ksToCentralJ2ks;
pub const utcToMountain = utcJ2ksToMountainJ2ks;
pub const utcToPacific = utcJ2ksToPacificJ2ks;
pub const easternToUtc = easternJ2ksToUtcJ2ks;
pub const centralToUtc = centralJ2ksToUtcJ2ks;
pub const mountainToUtc = mountainJ2ksToUtcJ2ks;
pub const pacificToUtc = pacificJ2ksToUtcJ2ks;
pub const unixToCentral = unixToCentralJ2ks;

test {
    _ = @import("_test/timezone.zig");
}
