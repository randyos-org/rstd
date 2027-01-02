//! Shapes for functions that take a scalar or a `@Vector` alike, so one call
//! converts a batch of values lane by lane: `Real` and `Int` name the float and
//! integer shape of an argument, `splat` fills every lane with a constant, and
//! `ofBool` turns a comparison into 0 and 1 to multiply by, in place of a
//! branch.

/// `T` with its element type replaced by `E`: `E` for a scalar `T`, else a
/// vector of `E` with as many lanes.
pub fn Like(comptime T: type, comptime E: type) type {
    return switch (@typeInfo(T)) {
        .vector => |v| @Vector(v.len, E),
        else => E,
    };
}

/// The element type of `T`: `T` itself for a scalar.
pub fn Elem(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .vector => |v| v.child,
        else => T,
    };
}

/// The float shape of an argument of type `T`: `f64` for a number literal.
pub fn Real(comptime T: type) type {
    return switch (T) {
        comptime_int, comptime_float => f64,
        else => T,
    };
}

/// The integer shape of an argument of type `T`: `i64` for a number literal.
pub fn Int(comptime T: type) type {
    return switch (T) {
        comptime_int, comptime_float => i64,
        else => T,
    };
}

/// `f64` lanes shaped like `T`: `f64` for a scalar or a number literal.
pub fn F64(comptime T: type) type {
    return Like(T, f64);
}

/// `i64` lanes shaped like `T`: `i64` for a scalar or a number literal.
pub fn I64(comptime T: type) type {
    return Like(T, i64);
}

/// Whether `T` is a float or a vector of floats.
pub fn isFloat(comptime T: type) bool {
    return switch (@typeInfo(Elem(T))) {
        .float, .comptime_float => true,
        else => false,
    };
}

/// `v` in every lane of `T`.
pub fn splat(comptime T: type, v: Elem(T)) T {
    return if (@typeInfo(T) == .vector) @splat(v) else v;
}

/// 1 in the lanes where `b` holds, else 0, as `E`.
pub fn ofBool(comptime E: type, b: anytype) Like(@TypeOf(b), E) {
    const u: Like(@TypeOf(b), u1) = @intFromBool(b);
    return switch (@typeInfo(E)) {
        .float => @floatFromInt(u),
        else => u,
    };
}

/// Whether `b` holds in any lane.
pub fn any(b: anytype) bool {
    return if (@typeInfo(@TypeOf(b)) == .vector) @reduce(.Or, b) else b;
}

test {
    _ = @import("_test/lanes.zig");
}
