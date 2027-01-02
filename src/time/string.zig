//! Time strings: ISO calendar dates, `YYYY:DDD:HH:MM:SS` day-of-year dates,
//! and `DD/HH:MM:SS.sss` spans.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const round = rstd.math.round;
const Writer = std.Io.Writer;

/// `x` rounded to `digits` decimals (to tens, hundreds, and so on when
/// negative), its integer part zero-padded to at least `zeropad` digits; null
/// `digits` prints `x` as is.
pub fn formatNumber(w: *Writer, x: f64, digits: ?i8, zeropad: u8) Writer.Error!void {
    const dig = digits orelse return w.print("{d}", .{x});
    const scalar = std.math.pow(f64, 10, @floatFromInt(dig));
    const y = round(x * scalar) / scalar;
    const prec: usize = @intCast(@max(0, dig));
    const width: usize = zeropad + if (prec > 0) prec + 1 else 0;
    if (y < 0) try w.writeByte('-');
    try w.print("{[y]d:0>[w].[p]}", .{ .y = @abs(y), .w = width, .p = prec });
}

/// `HH:MM:SS.sss`, the seconds with `sec_digits` decimals.
pub fn hmsToStr(w: *Writer, h: i64, m: i64, s: f64, sec_digits: u8) Writer.Error!void {
    try w.print("{d:0>2}:{d:0>2}:", .{ @abs(h), @abs(m) });
    try formatNumber(w, s, @intCast(sec_digits), 2);
}

/// `DD/HH:MM:SS.sss`, with a minus sign when `sign` is negative, `day_digits`
/// digits of days, and `daysep` after them.
pub fn dhmsToMetStr(w: *Writer, d: i64, h: i64, m: i64, s: f64, sign: i64, sec_digits: u8, day_digits: u8, daysep: u8) Writer.Error!void {
    if (sign < 0) try w.writeByte('-');
    try w.print("{[d]d:0>[n]}{[sep]c}", .{ .d = @abs(d), .n = day_digits, .sep = daysep });
    try hmsToStr(w, h, m, s, sec_digits);
}

/// `YYYY-MM-DDTHH:MM:SS` and `zone`, with a space for the `T` unless `use_T`
/// and `sec_digits` decimals of seconds.
pub fn ymdhmsToIso(w: *Writer, y: i64, mo: i64, d: i64, h: i64, m: i64, s: f64, use_T: bool, zone: []const u8, sec_digits: u8) Writer.Error!void {
    const tstr: u8 = if (use_T) 'T' else ' ';
    if (y < 0) try w.writeByte('-');
    try w.print("{d:0>4}-{d:0>2}-{d:0>2}{c}", .{ @abs(y), @abs(mo), @abs(d), tstr });
    try hmsToStr(w, h, m, s, sec_digits);
    try w.writeAll(zone);
}

/// `YYYY:DDD:HH:MM:SS`, with `sec_digits` decimals of seconds.
pub fn yDoyHmsToStr(w: *Writer, y: i64, doy: i64, h: i64, m: i64, s: f64, sec_digits: u8) Writer.Error!void {
    try w.print("{d:0>4}:", .{@abs(y)});
    try dhmsToMetStr(w, doy, h, m, s, 1, sec_digits, 3, ':');
}

/// `sec` seconds as `DD/HH:MM:SS.sss`.
pub fn secToDhmsStr(w: *Writer, sec: f64, sec_digits: u8) Writer.Error!void {
    const d, const h, const m, const s, const sign = time.secToDhms(sec, sec_digits);
    try dhmsToMetStr(w, d, h, m, s, sign, sec_digits, 2, '/');
}

/// `j2ks` as `YYYY-MM-DD HH:MM:SS`.
pub fn j2ksToYmdhmsStr(w: *Writer, j2ks: f64, sec_digits: u8) Writer.Error!void {
    const y, const mo, const d, const h, const m, const s = time.j2ksToYmdhms(j2ks, sec_digits);
    try ymdhmsToIso(w, y, mo, d, h, m, s, false, "", sec_digits);
}

/// `j2ks` as `YYYY:DDD:HH:MM:SS`.
pub fn j2ksToYDoyHmsStr(w: *Writer, j2ks: f64, sec_digits: u8) Writer.Error!void {
    const y, const doy, const h, const m, const s = time.j2ksToYDoyHms(j2ks, sec_digits);
    try yDoyHmsToStr(w, y, doy, h, m, s, sec_digits);
}

/// The older names, with `sec` for J2000 seconds.
pub const secToYmdhmsStr = j2ksToYmdhmsStr;
pub const secToYDoyHmsStr = j2ksToYDoyHmsStr;

test {
    _ = @import("_test/string.zig");
}
