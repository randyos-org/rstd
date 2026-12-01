//! The spectrum helpers, NumPy's `fftfreq`, `rfftfreq`, `fftshift` and
//! `ifftshift` (`numpy/fft/_helper.py`; #1139): the frequencies of a
//! transform's bins, and the zero frequency moved to the middle and back.

const std = @import("std");

pub const LengthError = error{SliceTooShort};

/// The frequencies of `n` bins at sample spacing `d`, into `out[0..n]`:
/// `[0, 1, ..., ⌈n/2⌉ - 1, -⌊n/2⌋, ..., -1] / (d n)` (NumPy's `fftfreq`);
/// nothing for `n` 0, where NumPy divides by zero.
pub fn binFrequencies(comptime T: type, n: usize, d: T, out: []T) LengthError!void {
    if (out.len < n) return error.SliceTooShort;
    if (n == 0) return;
    const val = 1 / (@as(T, @floatFromInt(n)) * d);
    const half = (n - 1) / 2 + 1;
    for (out[0..half], 0..) |*o, k| o.* = @as(T, @floatFromInt(k)) * val;
    for (out[half..n], 0..) |*o, k| o.* = -@as(T, @floatFromInt(n / 2 - k)) * val;
}

/// The frequencies of a real transform's `n / 2 + 1` bins, into
/// `out[0..n / 2 + 1]`: `[0, ..., ⌊n/2⌋] / (d n)` (NumPy's `rfftfreq`);
/// nothing for `n` 0.
pub fn realBinFrequencies(comptime T: type, n: usize, d: T, out: []T) LengthError!void {
    if (n == 0) return;
    if (out.len < n / 2 + 1) return error.SliceTooShort;
    const val = 1 / (@as(T, @floatFromInt(n)) * d);
    for (out[0 .. n / 2 + 1], 0..) |*o, k| o.* = @as(T, @floatFromInt(k)) * val;
}

/// `x` rotated right by `⌊n/2⌋` in place: the zero frequency to the middle
/// (NumPy's `fftshift`).
pub fn centerZeroFrequency(comptime T: type, x: []T) void {
    std.mem.rotate(T, x, x.len - x.len / 2);
}

/// `centerZeroFrequency`'s inverse: `x` rotated left by `⌊n/2⌋` (NumPy's
/// `ifftshift`).
pub fn uncenterZeroFrequency(comptime T: type, x: []T) void {
    std.mem.rotate(T, x, x.len / 2);
}
