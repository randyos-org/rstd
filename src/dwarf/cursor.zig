//! Reading DWARF's encodings one after another: a `std.Io.Reader` over a
//! section's bytes that only fails as bytes in memory can. x86 images are
//! little-endian, so this is.

const std = @import("std");

pub const Error = error{
    /// A value runs past the end of its section.
    Truncated,
    /// A LEB128 number needs more than 64 bits.
    NumberTooLarge,
};

pub const Cursor = struct {
    r: std.Io.Reader,

    /// Reads `data` from `off` on; past the end every read fails.
    pub fn at(data: []const u8, off: u64) Cursor {
        var r: std.Io.Reader = .fixed(data);
        r.seek = @intCast(@min(off, data.len));
        return .{ .r = r };
    }

    /// The offset of the next byte.
    pub fn pos(c: *const Cursor) u64 {
        return c.r.seek;
    }

    pub fn atEnd(c: *const Cursor) bool {
        return c.r.seek >= c.r.end;
    }

    pub fn int(c: *Cursor, comptime T: type) Error!T {
        return c.r.takeInt(T, .little) catch error.Truncated;
    }

    /// An unsigned number of `size` bytes, 0 to 8.
    pub fn sized(c: *Cursor, size: u8) Error!u64 {
        return c.r.takeVarInt(u64, .little, size) catch error.Truncated;
    }

    pub fn uleb(c: *Cursor) Error!u64 {
        return c.leb(u64);
    }

    pub fn sleb(c: *Cursor) Error!i64 {
        return c.leb(i64);
    }

    fn leb(c: *Cursor, comptime T: type) Error!T {
        return c.r.takeLeb128(T) catch |err| switch (err) {
            error.Overflow => error.NumberTooLarge,
            else => error.Truncated,
        };
    }

    pub fn bytes(c: *Cursor, len: u64) Error![]const u8 {
        const n = std.math.cast(usize, len) orelse return error.Truncated;
        return c.r.take(n) catch error.Truncated;
    }

    /// A string up to its zero, which is skipped.
    pub fn cstr(c: *Cursor) Error![]const u8 {
        return c.r.takeSentinel(0) catch error.Truncated;
    }
};
