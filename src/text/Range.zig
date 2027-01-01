//! A range of bytes in a text, `min` to `max`, the end not included.

const Range = @This();

min: u64 = 0,
max: u64 = 0,

/// Its ends in order.
pub fn of(a: u64, b: u64) Range {
    return .{ .min = @min(a, b), .max = @max(a, b) };
}

pub fn len(self: Range) u64 {
    return self.max - self.min;
}

pub fn contains(self: Range, x: u64) bool {
    return self.min <= x and x < self.max;
}
