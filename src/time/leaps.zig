//! TAI - UTC at a UTC or TAI epoch, from the leap seconds of an `Lsk`, for a
//! scalar or a `@Vector` of epochs (`rstd.math.lanes`).

const rstd = @import("rstd");
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const Lsk = rstd.time.Lsk;

pub fn getLeapsAtUtcJ2ks(lsk: Lsk, utc: anytype) Real(@TypeOf(utc)) {
    const F = Real(@TypeOf(utc));
    // if the current time equals the timestamp, it means
    // our current "seconds" are ambiguous.  If we had additional information
    // that can distinguish leap seconds, we could do that instead.
    // Since we do not, we are forced to use the same TAI
    // for 23:59:60 and 0:00:00 in this current implementation.

    const data = lsk.delta_at;

    // for epochs before the first leap second, return delta et at
    // the epoch of the leap second minus one second.
    var lastleap = data[0] - 1;
    var leap = splat(F, lastleap);

    for (0..data.len / 2) |i| {
        const newleap = data[2 * i];
        const epoch = data[2 * i + 1];
        // tai = utc + leap
        const dleap = newleap - lastleap;
        leap += lanes.ofBool(f64, @as(F, utc) >= splat(F, epoch)) * splat(F, dleap);
        lastleap = newleap;
    }

    return leap;
}

pub fn getLeapsAtTaiJ2ks(lsk: Lsk, tai: anytype) Real(@TypeOf(tai)) {
    const F = Real(@TypeOf(tai));
    const data = lsk.delta_at;

    // for epochs before the first leap second, return delta et at
    // the epoch of the leap second minus one second.
    var lastleap = data[0] - 1;
    var leap = splat(F, lastleap);

    for (0..data.len / 2) |i| {
        const newleap = data[2 * i];
        const epoch = data[2 * i + 1];
        // tai = utc + leap
        const dleap = newleap - lastleap;
        leap += lanes.ofBool(f64, (@as(F, tai) - splat(F, newleap)) >= splat(F, epoch)) * splat(F, dleap);
        lastleap = newleap;
    }

    return leap;
}

/// The older names.
pub const getLeapsAtUtc = getLeapsAtUtcJ2ks;
pub const getLeapsAtTai = getLeapsAtTaiJ2ks;

test {
    _ = @import("_test/leaps.zig");
}
