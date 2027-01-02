//! Checked big-endian reads of a table whose offsets a font may give wrong.

const rstd = @import("rstd");
const bytes = rstd.bytes;

const Reader = @This();

data: []const u8,

pub const Error = bytes.BytesError;

pub fn int(self: Reader, comptime T: type, at: usize) Error!T {
    const n = @divExact(@bitSizeOf(T), 8);
    if (at > self.data.len or self.data.len - at < n) return error.EndOfStream;
    return bytes.readIntBE(T, self.data[at..][0..n]);
}

/// An F2DOT14 number.
pub fn f2dot14(self: Reader, at: usize) Error!f64 {
    return @as(f64, @floatFromInt(try self.int(i16, at))) / (1 << 14);
}

/// A 16.16 number.
pub fn fixed(self: Reader, at: usize) Error!f64 {
    return @as(f64, @floatFromInt(try self.int(i32, at))) / (1 << 16);
}

/// An FWORD, in font units.
pub fn fword(self: Reader, at: usize) Error!f64 {
    return @floatFromInt(try self.int(i16, at));
}
