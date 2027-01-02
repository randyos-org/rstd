//! A time zone: that of this computer, a fixed offset, or one from the IANA
//! Time Zone Database. Times are in seconds since the start of 1970, for a
//! scalar or a `@Vector` of times alike (`rstd.math.lanes`).
const std = @import("std");
const rstd = @import("rstd");
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const tz = rstd.time.tz;

const seconds_per_day = std.time.s_per_day;

pub const AmbiguousError = error{Ambiguous};

/// The pass of each time of type `T` that the clocks show twice: 0 for the
/// first, 1 for the second.
pub fn Fold(comptime T: type) type {
    return lanes.Like(Real(T), u1);
}

pub const Zone = union(enum) {
    /// By the rules of the operating system.
    computer,
    /// A constant number of seconds ahead of Universal Time.
    fixed: f64,
    named: tz.Zones.Zone,

    /// The zone of this computer: by the system on Windows, else the IANA zone
    /// that `/etc/localtime` names in `zones`, else Universal Time.
    pub fn ofComputer(zones: *const tz.Zones, arena: std.mem.Allocator, io: std.Io) error{OutOfMemory}!Zone {
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const name = tz.computer.name(io, &buffer) orelse return .computer;
        const named = try zones.find(arena, name) orelse return .{ .fixed = 0 };
        return .{ .named = named };
    }

    /// Seconds that local time is ahead of Universal Time, daylight saving time included,
    /// at a time in seconds since the start of 1970.
    pub fn offsetAt(zone: Zone, seconds: anytype) Real(@TypeOf(seconds)) {
        const F = Real(@TypeOf(seconds));
        const s: F = seconds;
        if (@typeInfo(F) != .vector) return zone.offsetAtOne(s);
        var out: F = undefined;
        inline for (0..@typeInfo(F).vector.len) |i| out[i] = zone.offsetAtOne(s[i]);
        return out;
    }

    fn offsetAtOne(zone: Zone, seconds: f64) f64 {
        return switch (zone) {
            .computer => tz.computer.offsetAt(seconds),
            .fixed => |offset| offset,
            .named => |named| @floatFromInt(named.offsetAt(@intFromFloat(@round(std.math.clamp(seconds, -tz.constants.max_seconds, tz.constants.max_seconds))))),
        };
    }

    /// The Universal Time at which the clocks show `local`, both in seconds since
    /// the start of 1970. An hour that comes twice gives either one; a skipped
    /// hour counts on from before it, or back from after it.
    pub fn toUniversal(zone: Zone, local: anytype) Real(@TypeOf(local)) {
        const estimate = local - zone.offsetAt(local);
        return local - zone.offsetAt(estimate);
    }

    /// The next local midnight, in seconds since the start of 1970.
    pub fn midnightAfter(zone: Zone, seconds: anytype) Real(@TypeOf(seconds)) {
        const F = Real(@TypeOf(seconds));
        const s: F = seconds;
        const day = rstd.math.floor((s + zone.offsetAt(s)) / lanes.splat(F, seconds_per_day));
        return zone.toUniversal((day + lanes.splat(F, 1)) * lanes.splat(F, seconds_per_day));
    }

    /// The Universal Time at which the clocks show `local`. A time they show
    /// twice takes its `fold`; a null `fold` there is `error.Ambiguous`. A
    /// skipped time counts on from before it. Changes of the clocks are taken
    /// to be more than a day apart.
    pub fn universalOf(zone: Zone, local: anytype, fold: ?Fold(@TypeOf(local))) AmbiguousError!Real(@TypeOf(local)) {
        const F = Real(@TypeOf(local));
        const l: F = local;
        if (@typeInfo(F) != .vector) return zone.universalOfOne(l, fold);
        var out: F = undefined;
        inline for (0..@typeInfo(F).vector.len) |i| out[i] = try zone.universalOfOne(l[i], if (fold) |f| f[i] else null);
        return out;
    }

    fn universalOfOne(zone: Zone, local: f64, fold: ?u1) AmbiguousError!f64 {
        // the offsets a day before and after, as universal times
        const before = zone.offsetAtOne(local - seconds_per_day);
        const after = zone.offsetAtOne(local + seconds_per_day);
        const first = local - before;
        const second = local - after;
        const first_holds = zone.offsetAtOne(first) == before;
        const second_holds = zone.offsetAtOne(second) == after;
        if (first_holds and second_holds and first != second) {
            const f = fold orelse return error.Ambiguous;
            return if (f == 0) @min(first, second) else @max(first, second);
        }
        if (!first_holds and second_holds) return second;
        return first;
    }

    /// The local time of `universal`, and its fold: 1 where the clocks showed
    /// the same time before, else 0.
    pub fn localOf(zone: Zone, universal: anytype) struct { Real(@TypeOf(universal)), Fold(@TypeOf(universal)) } {
        const F = Real(@TypeOf(universal));
        const u: F = universal;
        if (@typeInfo(F) != .vector) return zone.localOfOne(u);
        var local: F = undefined;
        var fold: Fold(F) = undefined;
        inline for (0..@typeInfo(F).vector.len) |i| local[i], fold[i] = zone.localOfOne(u[i]);
        return .{ local, fold };
    }

    fn localOfOne(zone: Zone, universal: f64) struct { f64, u1 } {
        const local = universal + zone.offsetAtOne(universal);
        // an earlier universal time that the clocks showed the same
        const before = zone.offsetAtOne(universal - seconds_per_day);
        const earlier = local - before;
        return .{ local, @intFromBool(earlier < universal and zone.offsetAtOne(earlier) == before) };
    }
};

test {
    _ = @import("_test/zone.zig");
}
