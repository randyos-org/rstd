//! Time display formats: seconds, minutes, hours, or days as a number, or a
//! span, day-of-year date, or calendar date as a string.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const Writer = std.Io.Writer;

pub const TimeFormat = enum {
    s,
    m,
    h,
    d,
    dhms,
    y_doy_hms,
    ymdhms,

    pub const ParseError = error{UnknownTimeFormat};

    /// The one-letter code: `t` as in T-minus for a span, `g` as in GMT day,
    /// `c` as in calendar.
    pub fn code(f: TimeFormat) u8 {
        return switch (f) {
            .s => 's',
            .m => 'm',
            .h => 'h',
            .d => 'd',
            .dhms => 't',
            .y_doy_hms => 'g',
            .ymdhms => 'c',
        };
    }

    /// True for the formats that print a number.
    pub fn isFloat(f: TimeFormat) bool {
        return switch (f) {
            .s, .m, .h, .d => true,
            .dhms, .y_doy_hms, .ymdhms => false,
        };
    }

    /// A format by its name in any case, else by the code of its first letter
    /// (so `days` is `.d`).
    pub fn parse(input: []const u8) ParseError!TimeFormat {
        const names = @typeInfo(TimeFormat).@"enum".field_names;
        inline for (names) |name| {
            if (std.ascii.eqlIgnoreCase(input, name)) return @field(TimeFormat, name);
        }
        if (input.len == 0) return error.UnknownTimeFormat;
        const x = std.ascii.toLower(input[0]);
        inline for (names) |name| {
            const t = @field(TimeFormat, name);
            if (t.code() == x) return t;
        }
        return error.UnknownTimeFormat;
    }
};

/// `t` seconds in a format: a number, or the parts of a span or date.
pub const J2ksAsFmt = union(enum) {
    float: f64,
    dhms: struct { i64, i64, i64, f64, i64 },
    y_doy_hms: struct { i64, i64, i64, i64, f64 },
    ymdhms: struct { i64, i64, i64, i64, i64, f64 },
};

pub fn j2ksAsFmt(t: f64, f: TimeFormat, digits: ?u8) J2ksAsFmt {
    return switch (f) {
        .s => .{ .float = t },
        .m => .{ .float = t / time.min2sec },
        .h => .{ .float = t / time.hr2sec },
        .d => .{ .float = t / time.day2sec },
        .dhms => .{ .dhms = time.secToDhms(t, digits) },
        .y_doy_hms => .{ .y_doy_hms = time.j2ksToYDoyHms(t, digits) },
        .ymdhms => .{ .ymdhms = time.j2ksToYmdhms(t, digits) },
    };
}

/// `t` seconds in a format, with `digits` decimals; numbers zero-padded to
/// `zeropad` integer digits.
pub fn j2ksAsFmtStr(w: *Writer, t: f64, f: TimeFormat, digits: u8, zeropad: u8) Writer.Error!void {
    switch (j2ksAsFmt(t, f, digits)) {
        .float => |x| try time.formatNumber(w, x, @intCast(digits), zeropad),
        .dhms => try time.secToDhmsStr(w, t, digits),
        .y_doy_hms => try time.j2ksToYDoyHmsStr(w, t, digits),
        .ymdhms => try time.j2ksToYmdhmsStr(w, t, digits),
    }
}

/// A format with its digits and padding, for printing many times alike.
pub const TimeFormatter = struct {
    time_format: TimeFormat,
    digits: u8 = 0,
    zeropad: u8 = 0,

    pub fn j2ksAsFmt(self: TimeFormatter, t: f64) J2ksAsFmt {
        return fmtJ2ksAsFmt(t, self.time_format, self.digits);
    }

    pub fn j2ksAsFmtStr(self: TimeFormatter, w: *Writer, t: f64) Writer.Error!void {
        return fmtJ2ksAsFmtStr(w, t, self.time_format, self.digits, self.zeropad);
    }

    /// The older names, with `sec` for J2000 seconds.
    pub const secAsFmt = TimeFormatter.j2ksAsFmt;
    pub const secAsFmtStr = TimeFormatter.j2ksAsFmtStr;
};

const fmtJ2ksAsFmt = j2ksAsFmt;
const fmtJ2ksAsFmtStr = j2ksAsFmtStr;

/// The older names, with `sec` for J2000 seconds.
pub const SecAsFmt = J2ksAsFmt;
pub const secAsFmt = j2ksAsFmt;
pub const secAsFmtStr = j2ksAsFmtStr;

test {
    _ = @import("_test/fmt.zig");
}
