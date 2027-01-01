//! Readers of the JSON values that JSON-RPC's messages carry: a member of
//! an object, a string, a number, an array, a name of an enumeration. A
//! value of another type than the protocol's is `error.BadParams`.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const ReadError = Allocator.Error || error{
    /// A value is missing or of another type than the protocol's.
    BadParams,
};

/// The object `v` is.
pub fn object(v: Value) ReadError!std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => error.BadParams,
    };
}

/// The items of the array `v` is.
pub fn array(v: Value) ReadError![]const Value {
    return switch (v) {
        .array => |a| a.items,
        else => error.BadParams,
    };
}

/// The string `v` is.
pub fn string(v: Value) ReadError![]const u8 {
    return switch (v) {
        .string => |s| s,
        else => error.BadParams,
    };
}

/// The `u32` `v` is.
pub fn number(v: Value) ReadError!u32 {
    return switch (v) {
        .integer => |n| std.math.cast(u32, n) orelse error.BadParams,
        else => error.BadParams,
    };
}

/// The member `name` of the object `v`; null where `v` is no object or
/// has no such member, or it is null.
pub fn get(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    const m = switch (o) {
        .object => |m| m,
        else => return null,
    };
    const got = m.get(name) orelse return null;
    return if (got == .null) null else got;
}

/// The string member `name` of `v`, or null.
pub fn optString(v: ?Value, name: []const u8) ?[]const u8 {
    const s = get(v, name) orelse return null;
    return if (s == .string) s.string else null;
}

/// The string member `name` of `v`.
pub fn reqString(v: ?Value, name: []const u8) ReadError![]const u8 {
    return optString(v, name) orelse error.BadParams;
}

/// The enumeration `E`'s value named by the string member `name` of `v`;
/// `default` where it is missing or not known.
pub fn enumOf(comptime E: type, v: ?Value, name: []const u8, default: E) E {
    const s = optString(v, name) orelse return default;
    return std.meta.stringToEnum(E, s) orelse default;
}
